import CoolapkKit
import SwiftUI
import UIKit

public struct UserDetailView: View {
    public let uid: String
    public let initialUsername: String?
    public let initialAvatar: String?
    public let initialTab: String?

    @Environment(AppState.self) private var appState
    @Environment(\.zoomNamespace) private var zoomNamespace
    @State private var transitionSeed = UUID().uuidString
    @State private var profile: UserProfile?
    @State private var feedRowsByTab: [UserTab: [HomeFeedRow]] = [:]
    @State private var userCollections: [CollectionItem] = []
    @State private var followers: [UserBrief] = []
    @State private var following: [UserBrief] = []
    @State private var tab: UserTab = .home
    @State private var scrolledTab: UserTab? = .home
    @State private var pendingInitialTab: UserTab?
    @State private var didAttemptInitialTabResync = false
    @State private var tabErrors: [UserTab: String] = [:]
    @State private var loadedTabs: Set<UserTab> = []
    @State private var pageByTab: [UserTab: Int] = [:]
    @State private var hasMoreByTab: [UserTab: Bool] = [:]
    @State private var loadingTabs: Set<UserTab> = []
    @State private var loadingMoreTabs: Set<UserTab> = []
    @State private var profileLoadFailed = false
    @State private var isTogglingFollow = false
    @State private var suppressNextFollowTap = false
    @State private var secretFollowFeedbackTrigger = false
    @State private var headerScroll = EntityHeaderScrollCoordinator<UserTab>(initialHeaderHeight: 104, initialStripHeight: 52)
    @State private var tabTasks: [UserTab: Task<Void, Never>] = [:]
    @State private var recentUserTabOrder: [UserTab] = []

    private var showCollapsedNavToolbar: Bool {
        headerScroll.isNavCollapsed
    }

    private var resolvedNumericUID: String {
        if let id = profile?.id, !id.isEmpty {
            return id
        }
        return uid
    }

    private var displayTitle: String {
        if let name = profile?.username, !name.isEmpty {
            return name
        }
        if let initialUsername, !initialUsername.isEmpty {
            return initialUsername
        }
        return uid.allSatisfy(\.isNumber) ? "" : uid
    }

    @State private var ratingTargetFilter: String = "all"

    private enum UserTab: String, CaseIterable, Identifiable {
        case home = "主页"
        case feeds = "动态"
        case replies = "回复"
        case htmlFeeds = "图文"
        case qa = "问答"
        case coolpic = "酷图"
        case ratings = "点评"
        case goods = "好物"
        case ershou = "二手"
        case likes = "赞过"
        case collections = "收藏夹"
        case following = "关注"
        case fans = "粉丝"

        var id: String { rawValue }

        var apiKey: String {
            switch self {
            case .home: return "home"
            case .feeds: return "feeds"
            case .replies: return "replies"
            case .htmlFeeds: return "htmlFeeds"
            case .qa: return "qa"
            case .coolpic: return "coolpic"
            case .ratings: return "ratings"
            case .goods: return "goods"
            case .ershou: return "ershou"
            case .likes: return "likes"
            case .collections, .following, .fans: return ""
            }
        }
    }

    private var isSelfUser: Bool {
        appState.accounts.isLoggedIn && (
            appState.accounts.activeUID == resolvedNumericUID
            || appState.accounts.activeUID == uid
            || appState.currentUserProfile?.id == resolvedNumericUID
        )
    }

    private var visibleUserTabs: [UserTab] {
        let isSelf = isSelfUser
        let cloudTitles = Set(profile?.cloudTabTitles ?? [])
        return UserTab.allCases.filter { candidate in
            switch candidate {
            case .replies:
                return isSelf
            case .likes:
                return isSelf || cloudTitles.contains("赞过")
            case .home, .feeds, .following, .fans, .collections, .htmlFeeds, .qa, .coolpic, .ratings, .goods, .ershou:
                return true
            }
        }
    }

    public init(uid: String, initialUsername: String? = nil, initialAvatar: String? = nil, initialTab: String? = nil) {
        self.uid = uid
        self.initialUsername = initialUsername
        self.initialAvatar = initialAvatar.map(coolapkNormalizedURL)
        self.initialTab = initialTab
        let resolvedTab = UserTab(rawValue: initialTab ?? "") ?? .home
        self._tab = State(initialValue: resolvedTab)
        self._scrolledTab = State(initialValue: resolvedTab)
        self._pendingInitialTab = State(initialValue: resolvedTab == .home ? nil : resolvedTab)
    }

    public var body: some View {
        let userTabs = visibleUserTabs
        let activeUserTabIdx = userTabs.firstIndex(of: tab) ?? 0
        ScrollViewReader { proxy in
            ZStack(alignment: .top) {
                ScrollViewReader { horizontalProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(Array(userTabs.enumerated()), id: \.element) { idx, item in
                                Group {
                                    if headerScroll.isTabMounted(item, index: idx, activeIndex: activeUserTabIdx) {
                                        tabScrollPage(for: item)
                                    } else {
                                        Color.clear
                                    }
                                }
                                .containerRelativeFrame(.horizontal)
                                .frame(maxHeight: .infinity)
                                .id(item)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: $scrolledTab)
                    .scrollClipDisabled()
                    .onScrollGeometryChange(for: HorizontalPagerGeometry.self) { geo in
                        HorizontalPagerGeometry(
                            containerWidth: geo.containerSize.width,
                            contentWidth: geo.contentSize.width,
                            offsetX: geo.contentOffset.x + geo.contentInsets.leading
                        )
                    } action: { _, pagerGeo in
                        syncInitialHorizontalPage(pagerGeo: pagerGeo, userTabs: userTabs, proxy: horizontalProxy)
                    }
                }

                PinnedEntityHeaderOverlay(
                    coordinator: headerScroll,
                    hasHeader: true
                ) {
                    headerCard
                        .padding(.top, 8)
                } tabStrip: {
                    EmptyView()
                }
            }
            .bottomCategoryWheel(
                items: visibleUserTabs,
                selection: tab,
                titleProvider: { $0.rawValue },
                isEdgeMinimized: headerScroll.isWheelEdgeMinimized,
                onSelect: { selected in
                    pendingInitialTab = nil
                    tab = selected
                },
                onReselect: { current in
                    withAnimation(.snappy) {
                        proxy.scrollTo("user-top-\(current.rawValue)", anchor: .top)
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
            .navigationTitle(displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showCollapsedNavToolbar, (profile != nil || initialAvatar != nil) {
                    let loginPrimary = profile?.loginTime.map { "活跃 · \(Formatting.relativeTime($0))" }
                        ?? (profile?.location.isEmpty == false ? profile!.location : "")
                    let deviceSecondary = profile?.deviceTitle.isEmpty == false
                        ? profile!.deviceTitle
                        : (profile.map { "\(Formatting.count($0.fansNum)) 粉丝" } ?? "")
                    CollapsedNavEntityToolbar(
                        avatarURL: profile?.avatar ?? initialAvatar ?? "",
                        primaryLine: loginPrimary,
                        secondaryLine: deviceSecondary,
                        isFollowed: profile.map(isFollowingUser) ?? appState.localFollow.contains(uid: resolvedNumericUID),
                        showFollowButton: profile != nil && resolvedNumericUID != appState.accounts.activeUID,
                        isDisabled: isTogglingFollow,
                        onTapAvatar: {
                            withAnimation(.snappy) {
                                proxy.scrollTo("user-top-\(tab.rawValue)", anchor: .top)
                            }
                        },
                        onTapFollow: {
                            if let profile {
                                Task { await handleFollowTap(profile: profile) }
                            }
                        }
                    )
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    let targetUID = (profile?.id.isEmpty == false ? profile!.id : resolvedNumericUID)
                    Button {
                        appState.push(.scopedSearch(
                            context: ScopedSearchContext(
                                kind: .user,
                                title: displayTitle,
                                pageType: "user",
                                pageParam: targetUID
                            ),
                            transitionID: nil
                        ))
                    } label: {
                        Label("搜索用户", systemImage: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索用户")

                    if resolvedNumericUID != appState.accounts.activeUID && appState.accounts.isLoggedIn {
                        Button {
                            let targetName = profile?.username ?? initialUsername ?? ""
                            let targetAvatar = profile?.avatar ?? initialAvatar ?? ""
                            appState.push(.chat(
                                ukey: targetUID,
                                uid: targetUID,
                                username: targetName,
                                avatar: targetAvatar
                            ))
                        } label: {
                            Label("发私信", systemImage: "envelope")
                        }
                        .accessibilityLabel("发私信")
                    }

                    if resolvedNumericUID != appState.accounts.activeUID {
                        Menu {
                            Button {
                                if let profile {
                                    toggleLocalFollow(profile: profile)
                                } else {
                                    if appState.localFollow.contains(uid: uid) {
                                        appState.localFollow.unfollow(uid: uid)
                                        appState.showToast("已取消本机关注")
                                    } else {
                                        appState.localFollow.follow(
                                            uid: uid,
                                            username: initialUsername ?? uid,
                                            avatar: initialAvatar ?? ""
                                        )
                                        appState.showToast(appState.accounts.isLoggedIn ? "已加入悄悄关注" : "已加入本机关注")
                                    }
                                }
                            } label: {
                                Label(
                                    appState.localFollow.contains(uid: uid) ? "取消本机关注" : "加入本机/悄悄关注",
                                    systemImage: "eye.slash"
                                )
                            }
                            Button(role: .destructive) {
                                appState.blacklist.toggleUser(uid)
                                appState.showToast(appState.blacklist.isUserBlocked(uid) ? "已加入黑名单" : "已移出黑名单")
                            } label: {
                                Label(
                                    appState.blacklist.isUserBlocked(uid) ? "移出黑名单" : "屏蔽此用户",
                                    systemImage: "hand.raised"
                                )
                            }
                        } label: {
                            Label("更多选项", systemImage: "ellipsis")
                        }
                        .accessibilityLabel("更多选项")
                    }
                }
            }
            .onChange(of: scrolledTab) { _, newTab in
                guard let newTab else { return }
                if let pending = pendingInitialTab, newTab != pending {
                    return
                }
                if newTab != tab {
                    tab = newTab
                }
            }
            .onChange(of: tab) { _, nextTab in
                if let pending = pendingInitialTab, nextTab != pending {
                    pendingInitialTab = nil
                }
                headerScroll.switchToTab(nextTab)
                if scrolledTab != nextTab {
                    withAnimation(.snappy(duration: 0.24)) {
                        scrolledTab = nextTab
                    }
                }
                startLoadTab(nextTab, force: false)
            }
            .onAppear {
                if profile == nil, let cached = appState.cachedUserProfile(uid: uid) {
                    profile = cached
                }
                headerScroll.activateInitialTab(tab)
            }
            .task(id: uid) {
                if profile == nil, let cached = appState.cachedUserProfile(uid: uid) {
                    profile = cached
                }
                headerScroll.activateInitialTab(tab)
                async let headerLoad: Void = reloadProfileHeader(showPromptOnCaptcha: false)
                async let tabLoad: Void = reloadTab(tab, force: !loadedTabs.contains(tab))
                _ = await (headerLoad, tabLoad)
            }
            .onDisappear {
                for task in tabTasks.values {
                    task.cancel()
                }
                tabTasks.removeAll()
            }
        }
    }

    private struct HorizontalPagerGeometry: Equatable {
        let containerWidth: CGFloat
        let contentWidth: CGFloat
        let offsetX: CGFloat
    }

    private func syncInitialHorizontalPage(
        pagerGeo: HorizontalPagerGeometry,
        userTabs: [UserTab],
        proxy: ScrollViewProxy
    ) {
        guard let targetTab = pendingInitialTab,
              pagerGeo.containerWidth > 0,
              let targetIndex = userTabs.firstIndex(of: targetTab) else { return }
        let expectedX = CGFloat(targetIndex) * pagerGeo.containerWidth
        guard pagerGeo.contentWidth >= expectedX + pagerGeo.containerWidth - 2 else { return }
        if abs(pagerGeo.offsetX - expectedX) <= 2 {
            pendingInitialTab = nil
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
                if pendingInitialTab == targetTab {
                    scrolledTab = nil
                }
            }
            await Task.yield()
            guard pendingInitialTab == targetTab else { return }
            var jumpTx = Transaction(animation: nil)
            jumpTx.disablesAnimations = true
            withTransaction(jumpTx) {
                scrolledTab = targetTab
                proxy.scrollTo(targetTab, anchor: .leading)
            }
            try? await Task.sleep(for: .milliseconds(350))
            if pendingInitialTab == targetTab {
                pendingInitialTab = nil
            }
        }
    }

    private func startLoadTab(_ targetTab: UserTab, force: Bool) {
        tabTasks[targetTab]?.cancel()
        tabTasks[targetTab] = Task {
            if profile == nil, !uid.allSatisfy(\.isNumber) {
                await reloadProfileHeader(showPromptOnCaptcha: false)
            }
            await reloadTab(targetTab, force: force)
        }
    }

    private func tabScrollPage(for item: UserTab) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                Color.clear
                    .frame(height: max(0, headerScroll.topSpacerHeight(hasHeader: true, hasStrip: false)))
                    .id("user-top-\(item.rawValue)")
                LazyVStack(alignment: .leading, spacing: 10) {
                    tabBody(for: item)
                }
                .padding(.bottom, 16)
            }
            .background {
                ActiveContentScrollViewBinder(isActive: item == tab)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .onScrollGeometryChange(for: VerticalScrollMetrics.self) { geo in
            VerticalScrollMetrics(geometry: geo)
        } action: { _, metrics in
            headerScroll.recordScrollMetrics(metrics, for: item)
        }
        .refreshable {
            await reloadProfileHeader(showPromptOnCaptcha: true)
            await reloadTab(item, force: true)
        }
    }

    private func isFollowingUser(_ profile: UserProfile) -> Bool {
        let isLocal = appState.localFollow.contains(uid: profile.id)
        let isCloud = appState.accounts.isLoggedIn && appState.settings.enableCloudFollowLoad && profile.isFollowed
        return isLocal || isCloud
    }

    private var headerCard: some View {
        let effectiveProfile = profile ?? appState.cachedUserProfile(uid: uid)
        let avatarURL = (effectiveProfile?.avatar.isEmpty == false ? effectiveProfile!.avatar : (initialAvatar ?? ""))
        let shownName = effectiveProfile?.username.isEmpty == false ? effectiveProfile!.username : displayTitle

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button {
                    if !avatarURL.isEmpty {
                        appState.openMedia(
                            [FeedMedia(sourceUrl: avatarURL)],
                            at: 0,
                            sourcePrefix: "user-avatar-\(transitionSeed)"
                        )
                    }
                } label: {
                    AvatarView(url: avatarURL, size: 64)
                        .applyZoomSource(id: "user-avatar-\(transitionSeed)-0", in: zoomNamespace, cornerRadius: 32)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if !shownName.isEmpty {
                            Text(shownName)
                                .font(.title3.weight(.bold))
                        }
                        if let profile {
                            Text("Lv.\(profile.level)")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                    }

                    if let profile {
                        if !profile.verifyLabel.isEmpty {
                            Text(profile.verifyLabel)
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                        }
                        if !profile.location.isEmpty {
                            Text(profile.location)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if profileLoadFailed {
                        Text("资料加载失败")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()

                if let profile, resolvedNumericUID != appState.accounts.activeUID {
                    followButton(profile: profile)
                } else if profileLoadFailed {
                    Button("重试") {
                        Task {
                            await reloadProfileHeader(showPromptOnCaptcha: true)
                            await reloadTab(tab, force: true)
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if let profile {
                if !profile.bio.isEmpty {
                    Text(profile.bio)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = profile.bio
                                appState.showToast("已复制签名")
                            } label: {
                                Label("复制签名", systemImage: "doc.on.doc")
                            }
                        }
                }

                userAttributeChips(profile)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        userStatsButtons(profile)
                        Spacer(minLength: 6)
                        if profile.productOwnerCount > 0 {
                            userEquipmentButton(profile)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 14) {
                            userStatsButtons(profile)
                            Spacer(minLength: 0)
                        }
                        if profile.productOwnerCount > 0 {
                            userEquipmentButton(profile)
                        }
                    }
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .c001CardStyle(cornerRadius: 22)
        .padding(.horizontal, 12)
        .animation(.easeInOut(duration: 0.2), value: profile?.id)
    }

    @ViewBuilder
    private func userStatsButtons(_ profile: UserProfile) -> some View {
        Button {
            withAnimation(.snappy) { tab = .feeds }
        } label: {
            Text("\(Formatting.count(profile.feedNum)) 动态")
                .lineLimit(1)
        }
        .buttonStyle(.plain)

        Button {
            withAnimation(.snappy) { tab = .following }
        } label: {
            Text("\(Formatting.count(profile.followNum)) 关注")
                .lineLimit(1)
        }
        .buttonStyle(.plain)

        Button {
            withAnimation(.snappy) { tab = .fans }
        } label: {
            Text("\(Formatting.count(profile.fansNum)) 粉丝")
                .lineLimit(1)
        }
        .buttonStyle(.plain)

        if profile.likeNum > 0 {
            Text("\(Formatting.count(profile.likeNum)) 获赞")
                .lineLimit(1)
        }
    }

    private func userEquipmentButton(_ profile: UserProfile) -> some View {
        let equipSourceID = "user-equip-\(transitionSeed)-\(profile.id)"
        return Button {
            appState.push(.page(
                link: "/user/productList?uid=\(profile.id)&type=owner",
                title: "\(profile.username) 的数码装备",
                transitionID: equipSourceID
            ))
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "cpu")
                Text("\(profile.productOwnerCount) 件装备")
                    .lineLimit(1)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Capsule())
            .glassEffect(.regular.interactive(), in: .capsule)
            .foregroundStyle(Color.accentColor)
            .applyZoomSource(id: equipSourceID, in: zoomNamespace)
        }
        .buttonStyle(.plain)
    }

    private func followButton(profile: UserProfile) -> some View {
        let isLocalFollowed = appState.localFollow.contains(uid: profile.id)
        let isCloudFollowed = appState.accounts.isLoggedIn && appState.settings.enableCloudFollowLoad && profile.isFollowed
        let labelText: String
        if isCloudFollowed && isLocalFollowed {
            labelText = "已关注"
        } else if isCloudFollowed {
            labelText = "已关注（云端）"
        } else if isLocalFollowed {
            labelText = "已关注（本机）"
        } else {
            labelText = "关注"
        }

        return Button {
            if suppressNextFollowTap {
                suppressNextFollowTap = false
                return
            }
            Task { await handleFollowTap(profile: profile) }
        } label: {
            HStack(spacing: 5) {
                if isTogglingFollow {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(labelText)
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .foregroundStyle((isCloudFollowed || isLocalFollowed) ? Color.primary : Color.white)
            .background(
                (isCloudFollowed || isLocalFollowed) ? Color(uiColor: .tertiarySystemFill) : Color.accentColor,
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        (isCloudFollowed || isLocalFollowed)
                            ? Color(uiColor: .separator).opacity(0.45)
                            : Color.white.opacity(0.28),
                        lineWidth: 0.8
                    )
            }
        }
        .buttonStyle(.plain)
        .disabled(isTogglingFollow)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                if appState.accounts.isLoggedIn,
                   appState.settings.defaultFollowTarget == .cloud,
                   appState.localFollow.secretFollowEnabled {
                    suppressNextFollowTap = true
                    secretFollowFeedbackTrigger.toggle()
                    toggleLocalFollow(profile: profile)
                }
            }
        )
        .sensoryFeedback(.impact(weight: .medium), trigger: secretFollowFeedbackTrigger)
    }

    @ViewBuilder
    private func userAttributeChips(_ profile: UserProfile) -> some View {
        let genderAstro = [profile.genderText, profile.astro].filter { !$0.isEmpty }.joined(separator: " · ")
        let activeText: String = {
            if profile.isRecentlyOnline { return "当前在线" }
            if let t = profile.loginTime { return "\(Formatting.relativeTime(t))活跃" }
            return ""
        }()
        let hasChips = !activeText.isEmpty || !genderAstro.isEmpty || !profile.ipLocation.isEmpty || !profile.regDaysText.isEmpty || !profile.deviceTitle.isEmpty
        if hasChips {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if !activeText.isEmpty {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(profile.isRecentlyOnline ? Color.green : Color.secondary.opacity(0.5))
                                .frame(width: 6, height: 6)
                            Text(activeText)
                        }
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                        .foregroundStyle(profile.isRecentlyOnline ? Color.green : Color.secondary)
                    }
                    if !genderAstro.isEmpty {
                        Text(genderAstro)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    if !profile.ipLocation.isEmpty {
                        Text("IP \(profile.ipLocation)")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    if !profile.regDaysText.isEmpty {
                        Text(profile.regDaysText)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    if !profile.deviceTitle.isEmpty {
                        Label(profile.deviceTitle, systemImage: "iphone")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollEdgeEffectHidden(true)
        }
    }

    private func isTabEmpty(_ item: UserTab) -> Bool {
        switch item {
        case .home:
            let cards = (profile ?? appState.cachedUserProfile(uid: uid))?.homeTabCards ?? []
            return cards.isEmpty
        case .feeds, .replies, .htmlFeeds, .qa, .coolpic, .ratings, .goods, .ershou, .likes:
            return (feedRowsByTab[item] ?? []).isEmpty
        case .collections: return userCollections.isEmpty
        case .following:
            let isSelf = appState.accounts.isLoggedIn && (appState.accounts.activeUID == uid || appState.currentUserProfile?.id == uid)
            return following.isEmpty && (!isSelf || appState.localFollow.users.isEmpty)
        case .fans: return followers.isEmpty
        }
    }

    @ViewBuilder
    private func tabBody(for item: UserTab) -> some View {
        let isEmpty = isTabEmpty(item)
        let hasLoaded = loadedTabs.contains(item)
        let isLoadingTab = loadingTabs.contains(item)

        if item == .ratings {
            ratingsFilterBar
        }

        if (!hasLoaded || isLoadingTab) && isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 200)
                .padding(.vertical, 40)
        } else if isEmpty {
            if let errMsg = tabErrors[item], !errMsg.isEmpty {
                ContentUnavailableView {
                    Label("暂时无法加载", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errMsg.contains("官方") ? "酷安服务端限制第三方客户端读取此用户的回复列表" : errMsg)
                } actions: {
                    Button("重试") {
                        Task { await reloadTab(item, force: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ContentUnavailableView("暂无\(item.rawValue)", systemImage: "tray")
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        } else {
            switch item {
            case .home:
                userHomeCardsBody
            case .ratings:
                feedList(feedRowsByTab[item] ?? [], for: item)
            case .feeds, .replies, .htmlFeeds, .qa, .coolpic, .goods, .ershou, .likes:
                feedList(feedRowsByTab[item] ?? [], for: item)
            case .collections:
                ForEach(Array(userCollections.enumerated()), id: \.element.id) { idx, col in
                    CollectionRowView(item: col)
                        .onAppear {
                            if idx >= userCollections.count - 8 { Task { await loadMore(for: .collections) } }
                        }
                }
            case .following:
                let isSelf = appState.accounts.isLoggedIn && (appState.accounts.activeUID == resolvedNumericUID || appState.accounts.activeUID == uid || appState.currentUserProfile?.id == resolvedNumericUID)
                let cloudUIDs = Set(following.map(\.id))
                let localOnlyUsers = isSelf ? appState.localFollow.users.filter { !cloudUIDs.contains($0.uid) } : []
                ForEach(localOnlyUsers) { local in
                    UserRowView(
                        user: UserBrief(
                            id: local.uid,
                            username: local.username,
                            avatar: local.avatar,
                            isFollowed: true,
                            bio: "UID: \(local.uid)"
                        ),
                        originBadgeIsCloud: false,
                        showBothOriginBadges: false,
                        contextDeleteTitle: "取消本机关注",
                        onContextDelete: {
                            appState.localFollow.unfollow(uid: local.uid)
                        }
                    )
                }
                ForEach(Array(following.enumerated()), id: \.element.id) { idx, user in
                    let alsoLocal = isSelf && appState.localFollow.contains(uid: user.id)
                    UserRowView(
                        user: user,
                        originBadgeIsCloud: isSelf ? true : nil,
                        showBothOriginBadges: alsoLocal
                    )
                    .onAppear {
                        if idx >= following.count - 8 { Task { await loadMore(for: .following) } }
                    }
                }
            case .fans:
                ForEach(Array(followers.enumerated()), id: \.element.id) { idx, user in
                    UserRowView(user: user)
                        .onAppear {
                            if idx >= followers.count - 8 { Task { await loadMore(for: .fans) } }
                        }
                }
            }
        }
    }

    private struct RatingFilterOption: Identifiable, Hashable {
        let id: String
        let title: String
    }

    private let ratingFilterOptions: [RatingFilterOption] = [
        RatingFilterOption(id: "all", title: "全部点评"),
        RatingFilterOption(id: "product", title: "只看数码"),
        RatingFilterOption(id: "apk", title: "只看应用")
    ]

    private var ratingsFilterBar: some View {
        let selectedOption = ratingFilterOptions.first { $0.id == ratingTargetFilter } ?? ratingFilterOptions[0]
        return FloatingTabStrip(
            items: ratingFilterOptions,
            selection: selectedOption,
            titleProvider: \.title,
            onSelect: { option in
                guard ratingTargetFilter != option.id else { return }
                ratingTargetFilter = option.id
                Task { await reloadTab(.ratings, force: true) }
            },
            onReselect: { _ in
                Task { await reloadTab(.ratings, force: true) }
            }
        )
    }

    @ViewBuilder
    private var userHomeCardsBody: some View {
        let cards = (profile ?? appState.cachedUserProfile(uid: uid))?.homeTabCards ?? []
        ForEach(cards) { card in
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(card.title)
                        .font(.headline)
                    Spacer()
                    if !card.url.isEmpty || !card.users.isEmpty || !card.feeds.isEmpty {
                        let moreSourceID = "uhmore-\(transitionSeed)-\(card.id)"
                        Button {
                            handleHomeCardViewAllTap(card, transitionID: moreSourceID)
                        } label: {
                            HStack(spacing: 3) {
                                Text("查看全部")
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .contentShape(Capsule())
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .foregroundStyle(Color.accentColor)
                            .applyZoomCapsuleSource(id: moreSourceID, in: zoomNamespace)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)

                if !card.users.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(card.users) { u in
                                let uSourceID = "uhuser-\(transitionSeed)-\(card.id)-\(u.id)"
                                Button {
                                    appState.push(.user(uid: u.id, initialUsername: u.username, initialAvatar: u.avatar, transitionID: uSourceID))
                                } label: {
                                    VStack(spacing: 6) {
                                        AvatarView(url: u.avatar, size: 52)
                                        Text(u.username)
                                            .font(.caption)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .frame(width: 74)
                                    }
                                    .padding(.vertical, 4)
                                    .padding(.horizontal, 2)
                                    .applyZoomSource(id: uSourceID, in: zoomNamespace)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    .c001CardStyle(cornerRadius: 20)
                    .padding(.horizontal, 12)
                }

                if !card.links.isEmpty {
                    IconLinksScrollView(links: card.links)
                }

                ForEach(card.feeds.filter { !appState.deletedFeedIDs.contains($0.id) }) { feed in
                    FeedRowView(feed: feed)
                }
            }
        }
    }

    private func handleHomeCardViewAllTap(_ card: UserHomeSectionCard, transitionID: String) {
        let lowerURL = card.url.lowercased()
        let lowerTitle = card.title.lowercased()
        if !card.users.isEmpty || lowerURL.contains("followlist") || lowerTitle.contains("关注的人") || lowerTitle.contains("关注的酷友") {
            withAnimation(.snappy(duration: 0.22)) {
                tab = .following
            }
            return
        }
        if lowerURL.contains("fanslist") || lowerTitle.contains("粉丝") {
            withAnimation(.snappy(duration: 0.22)) {
                tab = .fans
            }
            return
        }
        if !card.feeds.isEmpty || lowerTitle.contains("动态") {
            withAnimation(.snappy(duration: 0.22)) {
                tab = .feeds
            }
            return
        }
        var targetURL = card.url
        if !targetURL.isEmpty && !targetURL.contains("uid=") {
            let sep = targetURL.contains("?") ? "&" : "?"
            targetURL = "\(targetURL)\(sep)uid=\(resolvedNumericUID)"
        }
        if !targetURL.isEmpty {
            appState.openRawLink(targetURL, title: card.title, transitionID: transitionID)
        }
    }

    private func feedList(_ items: [HomeFeedRow], for activeTab: UserTab) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { idx, row in
            HomeRowRenderer(row: row)
                .onAppear {
                    ImagePipeline.shared.preheatRows(items, from: idx)
                    if idx >= items.count - 8 { Task { await loadMore(for: activeTab) } }
                }
        }
    }

    private func reloadProfileHeader(showPromptOnCaptcha: Bool) async {
        profileLoadFailed = false
        do {
            let loaded = try await API.userProfile(uid: uid)
            guard !Task.isCancelled else { return }
            appState.cacheUserProfile(loaded)
            withAnimation(.smooth(duration: 0.24)) {
                profile = loaded
            }
        } catch {
            guard !Task.isCancelled else { return }
            if profile == nil {
                profileLoadFailed = true
            }
            _ = await appState.handleAPIError(error, allowCaptchaPrompt: showPromptOnCaptcha)
        }
    }

    private func touchUserTab(_ target: UserTab) {
        recentUserTabOrder.removeAll { $0 == target }
        recentUserTabOrder.append(target)
        while recentUserTabOrder.count > 8 {
            let evicted = recentUserTabOrder.removeFirst()
            guard evicted != target, evicted != tab, evicted != .home else { continue }
            feedRowsByTab.removeValue(forKey: evicted)
            loadedTabs.remove(evicted)
            pageByTab.removeValue(forKey: evicted)
            hasMoreByTab.removeValue(forKey: evicted)
            tabErrors.removeValue(forKey: evicted)
            headerScroll.evictTab(evicted)
        }
    }

    private func reloadTab(_ targetTab: UserTab, force: Bool) async {
        touchUserTab(targetTab)
        if !force && loadedTabs.contains(targetTab) {
            return
        }
        loadingTabs.insert(targetTab)
        defer {
            loadingTabs.remove(targetTab)
        }
        pageByTab[targetTab] = 1
        hasMoreByTab[targetTab] = true
        let targetUID = resolvedNumericUID
        do {
            tabErrors[targetTab] = nil
            switch targetTab {
            case .home:
                if profile == nil {
                    await reloadProfileHeader(showPromptOnCaptcha: false)
                }
                guard !Task.isCancelled else { return }
                loadedTabs.insert(.home)
                hasMoreByTab[.home] = false
            case .ratings:
                let fetched = try await API.userRatingFeeds(uid: targetUID, targetType: ratingTargetFilter, page: 1)
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.24)) {
                    feedRowsByTab[targetTab] = fetched
                    loadedTabs.insert(targetTab)
                }
                hasMoreByTab[targetTab] = !fetched.isEmpty
            case .feeds, .replies, .htmlFeeds, .qa, .coolpic, .goods, .ershou, .likes:
                let fetched = try await API.userTabFeeds(uid: targetUID, tabKey: targetTab.apiKey, page: 1)
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.24)) {
                    feedRowsByTab[targetTab] = fetched
                    loadedTabs.insert(targetTab)
                }
                hasMoreByTab[targetTab] = !fetched.isEmpty
            case .collections:
                if !appState.settings.enableCloudFavoritesLoad {
                    userCollections = []
                    hasMoreByTab[.collections] = false
                    loadedTabs.insert(targetTab)
                    return
                }
                let fetched = try await API.collectionList(uid: targetUID, page: 1)
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.24)) {
                    userCollections = fetched
                    loadedTabs.insert(targetTab)
                }
                hasMoreByTab[.collections] = !fetched.isEmpty
            case .following:
                if !appState.settings.enableCloudFollowLoad {
                    following = []
                    hasMoreByTab[.following] = false
                    loadedTabs.insert(targetTab)
                    return
                }
                let fetched = try await API.userList(uid: targetUID, followers: false, page: 1)
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.24)) {
                    following = fetched
                    loadedTabs.insert(targetTab)
                }
                hasMoreByTab[.following] = !fetched.isEmpty
                pageByTab[.following] = 1
                let isSelf = appState.accounts.isLoggedIn && (appState.accounts.activeUID == targetUID || appState.accounts.activeUID == uid || appState.currentUserProfile?.id == targetUID)
                if isSelf && appState.settings.enableCloudFollowLoad && !fetched.isEmpty {
                    let localUIDs = Set(appState.localFollow.users.map(\.uid))
                    var current = fetched
                    var currentPage = 1
                    var hasMore = true
                    while hasMore && currentPage < 8 && !localUIDs.isSubset(of: Set(current.map(\.id))) {
                        let next = currentPage + 1
                        let more = (try? await API.userList(uid: targetUID, followers: false, page: next)) ?? []
                        guard !Task.isCancelled else { return }
                        var seen = Set(current.map(\.id))
                        let unique = more.filter { seen.insert($0.id).inserted }
                        if unique.isEmpty {
                            hasMore = false
                        } else {
                            current.append(contentsOf: unique)
                            currentPage = next
                        }
                    }
                    if current.count > following.count {
                        following = current
                        pageByTab[.following] = currentPage
                        hasMoreByTab[.following] = hasMore
                    }
                }
            case .fans:
                if !appState.settings.enableCloudFollowLoad {
                    followers = []
                    hasMoreByTab[.fans] = false
                    loadedTabs.insert(targetTab)
                    return
                }
                let fetched = try await API.userList(uid: targetUID, followers: true, page: 1)
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.24)) {
                    followers = fetched
                    loadedTabs.insert(targetTab)
                }
                hasMoreByTab[.fans] = !fetched.isEmpty
            }
        } catch {
            guard !Task.isCancelled else { return }
            tabErrors[targetTab] = error.localizedDescription
            loadedTabs.insert(targetTab)
            if !error.localizedDescription.contains("官方") {
                _ = await appState.handleAPIError(error)
            }
        }
    }

    private func loadMore(for targetTab: UserTab) async {
        guard hasMoreByTab[targetTab] != false,
              !loadingTabs.contains(targetTab),
              !loadingMoreTabs.contains(targetTab) else { return }
        loadingMoreTabs.insert(targetTab)
        defer { loadingMoreTabs.remove(targetTab) }
        let next = (pageByTab[targetTab] ?? 1) + 1
        let targetUID = resolvedNumericUID
        do {
            switch targetTab {
            case .home:
                hasMoreByTab[.home] = false
            case .ratings:
                let fetched = try await API.userRatingFeeds(uid: targetUID, targetType: ratingTargetFilter, page: next)
                let current = feedRowsByTab[targetTab] ?? []
                var seen = Set(current.map(\.id))
                let unique = fetched.filter { seen.insert($0.id).inserted }
                feedRowsByTab[targetTab] = current + unique
                hasMoreByTab[targetTab] = !unique.isEmpty
            case .feeds, .replies, .htmlFeeds, .qa, .coolpic, .goods, .ershou, .likes:
                let fetched = try await API.userTabFeeds(uid: targetUID, tabKey: targetTab.apiKey, page: next)
                let current = feedRowsByTab[targetTab] ?? []
                var seen = Set(current.map(\.id))
                let unique = fetched.filter { seen.insert($0.id).inserted }
                feedRowsByTab[targetTab] = current + unique
                hasMoreByTab[targetTab] = !unique.isEmpty
            case .collections:
                let fetched = try await API.collectionList(uid: targetUID, page: next)
                var seen = Set(userCollections.map(\.id))
                let unique = fetched.filter { seen.insert($0.id).inserted }
                userCollections.append(contentsOf: unique)
                hasMoreByTab[.collections] = !unique.isEmpty
            case .following:
                let fetched = try await API.userList(uid: targetUID, followers: false, page: next)
                var seen = Set(following.map(\.id))
                let unique = fetched.filter { seen.insert($0.id).inserted }
                following.append(contentsOf: unique)
                hasMoreByTab[.following] = !unique.isEmpty
            case .fans:
                let fetched = try await API.userList(uid: targetUID, followers: true, page: next)
                var seen = Set(followers.map(\.id))
                let unique = fetched.filter { seen.insert($0.id).inserted }
                followers.append(contentsOf: unique)
                hasMoreByTab[.fans] = !unique.isEmpty
            }
            if hasMoreByTab[targetTab] == true {
                pageByTab[targetTab] = next
            } else {
                appState.showToast("没有更多内容了")
            }
        } catch {
            _ = await appState.handleAPIError(error, allowCaptchaPrompt: false)
        }
    }

    private func handleFollowTap(profile: UserProfile) async {
        if appState.localFollow.contains(uid: profile.id) && !profile.isFollowed {
            appState.localFollow.unfollow(uid: profile.id)
            appState.showToast("已取消本机关注")
            return
        }
        let shouldWriteCloud = appState.accounts.isLoggedIn && appState.settings.defaultFollowTarget == .cloud
        guard shouldWriteCloud else {
            toggleLocalFollow(profile: profile)
            return
        }
        guard !isTogglingFollow else { return }
        isTogglingFollow = true
        defer { isTogglingFollow = false }

        let targetUID = profile.id
        let previous = profile.isFollowed
        let previousFans = profile.fansNum
        let next = !previous

        self.profile?.isFollowed = next
        self.profile?.fansNum = max(0, previousFans + (next ? 1 : -1))

        do {
            try await API.followUser(uid: targetUID, follow: next)
            if !next && appState.localFollow.contains(uid: targetUID) {
                appState.localFollow.unfollow(uid: targetUID)
            }
            appState.showToast(next ? "已同步关注至云端" : "已取消关注")
        } catch {
            self.profile?.isFollowed = previous
            self.profile?.fansNum = previousFans
            let retried = await appState.handleAPIError(error)
            if retried {
                do {
                    try await API.followUser(uid: targetUID, follow: next)
                    self.profile?.isFollowed = next
                    self.profile?.fansNum = max(0, previousFans + (next ? 1 : -1))
                    if !next && appState.localFollow.contains(uid: targetUID) {
                        appState.localFollow.unfollow(uid: targetUID)
                    }
                    appState.showToast(next ? "已同步关注至云端" : "已取消关注")
                } catch {
                    _ = await appState.handleAPIError(error)
                }
            }
        }
    }

    private func toggleLocalFollow(profile: UserProfile) {
        if appState.localFollow.contains(uid: profile.id) {
            appState.localFollow.unfollow(uid: profile.id)
            appState.showToast("已取消本机关注")
        } else {
            appState.localFollow.follow(uid: profile.id, username: profile.username, avatar: profile.avatar)
            appState.showToast("已加入本机关注")
        }
    }
}
