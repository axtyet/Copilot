import CoolapkKit
import SwiftUI

public struct RootTabView: View {
    @Environment(AppState.self) private var appState
    @Namespace private var appZoomNamespace
    @State private var startupRelease: AppReleaseInfo?
    @State private var showStartupUpdateAlert = false
    @State private var didRunStartupUpdateCheck = false

    public init() {}

    public var body: some View {
        @Bindable var state = appState
        let visibleTabs = appState.settings.rootTabConfig.visibleTabs

        ZStack {
            TabView(selection: tabSelectionBinding) {
                ForEach(visibleTabs, id: \.rawValue) { tab in
                    Tab(
                        tab.title,
                        systemImage: tab.systemImage,
                        value: tab
                    ) {
                        tabNavigationStack(for: tab, state: $state)
                    }
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            .tabBarMinimizeBehavior(appState.settings.autoMinimizeTabBarOnScroll ? .onScrollDown : .never)
            .ignoresSafeArea(state.composeMode != nil ? .keyboard : [], edges: .bottom)
            .environment(\.zoomNamespace, appZoomNamespace)
            .environment(\.oledPureBlack, appState.settings.useOledPureBlackDarkMode)
            .onChange(of: appState.settings.rootTabConfig) { _, newConfig in
                let newTabs = newConfig.visibleTabs
                if !newTabs.contains(appState.selectedTab) {
                    appState.selectedTab = newTabs.first ?? .home
                }
            }
            .sheet(isPresented: $state.showOnboarding) {
                OnboardingView()
                    .interactiveDismissDisabled()
            }
            .sheet(isPresented: $state.showLoginSheet) {
                LoginSheet()
            }
            .sheet(isPresented: $state.showWebLoginSheet) {
                WebLoginSheet()
            }
            .sheet(item: $state.favoritePickerFeed) { feed in
                CollectionPickerSheet(feed: feed)
            }
            .sheet(item: $state.activeCaptchaRequest) { request in
                CaptchaWebViewSheet(challenge: request.challenge) { token in
                    appState.completeCaptcha(validateToken: token)
                }
            }
            .fullScreenCover(item: $state.mediaViewer) { presentation in
                MediaViewerView(presentation: presentation)
                    .environment(\.zoomNamespace, appZoomNamespace)
            }

            .fullScreenCover(item: $state.videoPlayer) { presentation in
                NativeVideoPlayerSheet(presentation: presentation)
                    .applyZoomTransition(sourceID: presentation.sourceID, in: appZoomNamespace)
            }

            ComposeFloatingOverlayHost(composeMode: $state.composeMode)
        }
        .overlay(alignment: .bottom) {
            if let toast = appState.toastMessage {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 64)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.22), value: appState.toastMessage)
        .alert("发现新版本 \(startupRelease?.tagName ?? "")", isPresented: $showStartupUpdateAlert) {
            if let directURL = startupRelease?.downloadURL ?? startupRelease?.htmlURL {
                Button("直接下载") {
                    UIApplication.shared.open(directURL)
                }
            }
            if let url = startupRelease?.htmlURL {
                Button("前往 GitHub 查看") {
                    UIApplication.shared.open(url)
                }
            }
            Button("暂不更新", role: .cancel) {}
        } message: {
            Text(startupRelease?.name ?? "")
        }
        .task(id: "\(appState.showOnboarding)|\(appState.settings.onboardingCompleted)") {
            guard !appState.showOnboarding,
                  appState.settings.onboardingCompleted,
                  !didRunStartupUpdateCheck else { return }
            didRunStartupUpdateCheck = true
            guard appState.settings.autoCheckUpdate else { return }
            try? await Task.sleep(for: .seconds(1.2))
            guard !appState.showOnboarding else { return }
            if let release = try? await UpdateChecker.fetchLatestRelease(),
               UpdateChecker.isNewerThanCurrent(release.tagName) {
                startupRelease = release
                showStartupUpdateAlert = true
            }
        }
    }

    @ViewBuilder
    private func tabNavigationStack(for tab: RootTab, state: Bindable<AppState>) -> some View {
        Group {
            switch tab {
            case .home:
                NavigationStack(path: state.homeNavigationPath) {
                    HomeView()
                        .navigationDestination(for: AppRoute.self, destination: destinationView)
                }
            case .partition:
                NavigationStack(path: state.partitionNavigationPath) {
                    PartitionHubView()
                        .c001NativeTopBar()
                        .navigationDestination(for: AppRoute.self, destination: destinationView)
                }
            case .follow:
                NavigationStack(path: state.followNavigationPath) {
                    FollowView(showsBackButton: false)
                        .c001NativeTopBar()
                        .navigationDestination(for: AppRoute.self, destination: destinationView)
                }
            case .swipe:
                NavigationStack(path: state.swipeNavigationPath) {
                    SwipeDeckView()
                        .c001NativeTopBar()
                        .navigationDestination(for: AppRoute.self, destination: destinationView)
                }
            case .profile:
                NavigationStack(path: state.profileNavigationPath) {
                    ProfileTabView()
                        .c001NativeTopBar()
                        .navigationDestination(for: AppRoute.self, destination: destinationView)
                }
            case .search:
                NavigationStack(path: state.searchNavigationPath) {
                    SearchView()
                        .c001NativeTopBar()
                        .navigationDestination(for: AppRoute.self, destination: destinationView)
                }
            }
        }
        .measureToolbarContainerWidth()
        .background {
            RootTabBarVisibilityReconciler(
                isSelectedTab: appState.selectedTab == tab,
                shouldHideTabBar: appState.activeTopRoute?.requiresHiddenTabBar == true,
                hasHiddenSeed: appState.hiddenTabBarSeed != nil,
                pathCount: navigationPathCount(for: tab),
                onClearTabSeed: {
                    appState.clearTabBarHiddenForTab(tab)
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
    }

    private func navigationPathCount(for tab: RootTab) -> Int {
        switch tab {
        case .home: appState.homeNavigationPath.count
        case .partition: appState.partitionNavigationPath.count
        case .follow: appState.followNavigationPath.count
        case .swipe: appState.swipeNavigationPath.count
        case .profile: appState.profileNavigationPath.count
        case .search: appState.searchNavigationPath.count
        }
    }

    private var tabSelectionBinding: Binding<RootTab> {
        Binding(
            get: { appState.selectedTab },
            set: { newTab in
                if newTab == appState.selectedTab {
                    appState.clearTabBarHiddenForTab(newTab)
                    switch newTab {
                    case .home:
                        if !appState.homeNavigationPath.isEmpty {
                            appState.homeNavigationPath.removeAll()
                        } else {
                            appState.homeDoubleTapTrigger += 1
                        }
                    case .partition:
                        appState.partitionNavigationPath.removeAll()
                    case .follow:
                        if !appState.followNavigationPath.isEmpty {
                            appState.followNavigationPath.removeAll()
                        } else {
                            appState.followDoubleTapTrigger += 1
                        }
                    case .swipe:
                        if !appState.swipeNavigationPath.isEmpty {
                            appState.swipeNavigationPath.removeAll()
                        } else {
                            appState.swipeDoubleTapTrigger += 1
                        }
                    case .profile:
                        appState.profileNavigationPath.removeAll()
                    case .search:
                        appState.searchNavigationPath.removeAll()
                    }
                } else {
                    appState.selectedTab = newTab
                }
            }
        )
    }

    @ViewBuilder
    private func destinationView(for route: AppRoute) -> some View {
        AppRouteDestinationView(route: route, zoomNamespace: appZoomNamespace)
    }
}

public struct AppRouteDestinationView: View {
    public let route: AppRoute
    public let zoomNamespace: Namespace.ID?

    public init(route: AppRoute, zoomNamespace: Namespace.ID? = nil) {
        self.route = route
        self.zoomNamespace = zoomNamespace
    }

    public var body: some View {
        switch route {
        case let .feed(id, initial, transitionID, scrollToComments):
            FeedDetailView(feedID: id, initialFeed: initial, scrollToComments: scrollToComments)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .user(uid, initialUsername, initialAvatar, transitionID, initialTab):
            UserDetailView(uid: uid, initialUsername: initialUsername, initialAvatar: initialAvatar, initialTab: initialTab)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .topic(tag, transitionID):
            TopicDetailView(tag: tag)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .product(id, initialTitle, transitionID):
            ProductDetailView(productID: id, initialTitle: initialTitle)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .app(id, initialTitle, transitionID):
            AppDetailView(appID: id, initialTitle: initialTitle)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .collection(id, initialTitle, transitionID):
            CollectionDetailView(collectionID: id, initialTitle: initialTitle)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .album(id, initialTitle, transitionID):
            AlbumDetailView(albumID: id, initialTitle: initialTitle)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .dyh(id, initialTitle, transitionID):
            DyhDetailView(dyhID: id, initialTitle: initialTitle)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .event(id, initial, transitionID):
            EventDetailView(eventID: id, initialEvent: initial)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .page(link, title, transitionID):
            PageFeedView(link: link, title: title)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .scopedSearch(context, _):
            ScopedSearchView(context: context)
                .c001NativeTopBar()
        case .partitionHub:
            PartitionHubView()
                .c001NativeTopBar()
        case let .followFeed(transitionID):
            FollowView(showsBackButton: true)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .productCategoryBrowser(initialCategory, transitionID):
            ProductCategoryBrowserView(initialCategory: initialCategory)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .coolpic(tag, transitionID):
            CoolPicView(initialTag: tag)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case .messages:
            MessagesView()
                .c001NativeTopBar()
                .modifier(TabBarHiddenRouteModifier())
        case let .chat(ukey, uid, username, avatar, transitionID):
            ChatThreadView(ukey: ukey, peerUID: uid, peerName: username, peerAvatar: avatar)
                .c001NativeTopBar()
                .modifier(TabBarHiddenRouteModifier())
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .history(transitionID):
            HistoryListView()
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .favorites(transitionID):
            FavoritesListView()
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .localFollowList(transitionID):
            LocalFollowListView()
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .myRecentVisits(transitionID):
            UserRecentVisitsView()
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .myLikes(transitionID):
            UserLikesListView()
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .myReplies(transitionID):
            UserRepliesListView()
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .accounts(transitionID):
            AccountsView()
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .settings(transitionID):
            SettingsView()
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .contentFilterSettings(transitionID):
            ContentFilterSettingsView()
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .blacklist(isTopic, transitionID):
            BlacklistView(isTopic: isTopic)
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .deviceIdentity(transitionID):
            DeviceIdentityView()
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .protocolParams(transitionID):
            ProtocolParamsView()
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .about(transitionID):
            AboutView()
                .c001NativeTopBar()
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        case let .web(url, transitionID):
            InAppWebView(url: url)
                .c001NativeTopBar()
                .modifier(TabBarHiddenRouteModifier())
                .applyZoomTransition(sourceID: transitionID, in: zoomNamespace)
        }
    }
}

private extension AppRoute {
    var requiresHiddenTabBar: Bool {
        switch self {
        case .messages, .chat, .web:
            return true
        default:
            return false
        }
    }
}

private struct TabBarHiddenRouteModifier: ViewModifier {
    @Environment(AppState.self) private var appState
    @State private var routeSeed = UUID().uuidString
    @State private var observedTab: RootTab?

    private var activeTopKeepsTabBarHidden: Bool {
        appState.activeTopRoute?.requiresHiddenTabBar == true
    }

    private var previousRouteKeepsTabBarHidden: Bool {
        appState.previousRouteBeforeTop?.requiresHiddenTabBar == true
    }

    func body(content: Content) -> some View {
        content
            .background {
                TabBarRouteLifecycleObserver(
                    shouldStayHiddenOnChildPush: {
                        activeTopKeepsTabBarHidden
                    },
                    shouldStayHiddenOnPop: {
                        previousRouteKeepsTabBarHidden
                    },
                    onWillAppear: { tabBarController, animated in
                        let tab = observedTab ?? appState.selectedTab
                        observedTab = tab
                        appState.setTabBarHidden(seed: routeSeed, tab: tab)
                        if let tabBarController, !tabBarController.isTabBarHidden {
                            tabBarController.setTabBarHidden(true, animated: animated)
                        }
                    },
                    onShouldReveal: { tabBarController, animated in
                        if !activeTopKeepsTabBarHidden {
                            appState.clearTabBarHiddenForTab(observedTab ?? appState.selectedTab)
                        }
                        appState.clearTabBarHidden(seed: routeSeed)
                        if appState.hiddenTabBarSeed == nil,
                           !activeTopKeepsTabBarHidden,
                           let tabBarController,
                           tabBarController.isTabBarHidden {
                            tabBarController.setTabBarHidden(false, animated: animated)
                        }
                    },
                    onRemovedFromStack: { tabBarController in
                        if !activeTopKeepsTabBarHidden {
                            appState.clearTabBarHiddenForTab(observedTab ?? appState.selectedTab)
                        }
                        appState.clearTabBarHidden(seed: routeSeed)
                        if appState.hiddenTabBarSeed == nil,
                           !activeTopKeepsTabBarHidden,
                           let tabBarController,
                           tabBarController.isTabBarHidden {
                            tabBarController.setTabBarHidden(false, animated: true)
                        }
                    }
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }
            .onAppear {
                let tab = appState.selectedTab
                observedTab = tab
                appState.setTabBarHidden(seed: routeSeed, tab: tab)
            }
    }
}

private struct TabBarRouteLifecycleObserver: UIViewControllerRepresentable {
    let shouldStayHiddenOnChildPush: @MainActor () -> Bool
    let shouldStayHiddenOnPop: @MainActor () -> Bool
    let onWillAppear: @MainActor (UITabBarController?, Bool) -> Void
    let onShouldReveal: @MainActor (UITabBarController?, Bool) -> Void
    let onRemovedFromStack: @MainActor (UITabBarController?) -> Void

    func makeUIViewController(context: Context) -> ObserverViewController {
        let controller = ObserverViewController()
        updateCallbacks(on: controller)
        return controller
    }

    func updateUIViewController(_ uiViewController: ObserverViewController, context: Context) {
        updateCallbacks(on: uiViewController)
    }

    static func dismantleUIViewController(_ uiViewController: ObserverViewController, coordinator: ()) {
        uiViewController.handleDismantle()
    }

    private func updateCallbacks(on controller: ObserverViewController) {
        controller.shouldStayHiddenOnChildPush = shouldStayHiddenOnChildPush
        controller.shouldStayHiddenOnPop = shouldStayHiddenOnPop
        controller.onWillAppear = onWillAppear
        controller.onShouldReveal = onShouldReveal
        controller.onRemovedFromStack = onRemovedFromStack
    }

    final class ObserverViewController: UIViewController {
        var shouldStayHiddenOnChildPush: (@MainActor () -> Bool)?
        var shouldStayHiddenOnPop: (@MainActor () -> Bool)?
        var onWillAppear: (@MainActor (UITabBarController?, Bool) -> Void)?
        var onShouldReveal: (@MainActor (UITabBarController?, Bool) -> Void)?
        var onRemovedFromStack: (@MainActor (UITabBarController?) -> Void)?

        private weak var cachedTabBarController: UITabBarController?
        private var lifecycleGeneration: UInt64 = 0

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        private func resolvedTabBarController() -> UITabBarController? {
            let found = (parent ?? self).tabBarController ?? tabBarController ?? cachedTabBarController
            if let found {
                cachedTabBarController = found
            }
            return found
        }

        private func isActiveInNavigationStack() -> Bool {
            let host = parent ?? self
            if host.isBeingDismissed || host.isMovingFromParent {
                return false
            }
            if let nav = host.navigationController {
                return nav.viewControllers.contains(host)
            }
            return false
        }

        func handleDismantle() {
            lifecycleGeneration &+= 1
            let tb = resolvedTabBarController()
            let removeAction = onRemovedFromStack
            if let tb, tb.isTabBarHidden, shouldStayHiddenOnPop?() != true, shouldStayHiddenOnChildPush?() != true {
                tb.setTabBarHidden(false, animated: true)
            }
            Task { @MainActor [weak tb] in
                removeAction?(tb)
            }
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            _ = resolvedTabBarController()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            lifecycleGeneration &+= 1
            let appearGen = lifecycleGeneration
            let tb = resolvedTabBarController()
            if let coordinator = transitionCoordinator, coordinator.isInteractive {
                // Interactive return back to this hidden-bar screen: commit hide cleanly once finger releases without cancelling.
                coordinator.notifyWhenInteractionChanges { [weak self, weak tb] context in
                    guard !context.isCancelled else { return }
                    Task { @MainActor [weak self, weak tb] in
                        guard let self,
                              self.lifecycleGeneration == appearGen,
                              self.isActiveInNavigationStack() else { return }
                        self.onWillAppear?(tb, true)
                    }
                }
            } else {
                onWillAppear?(tb, animated)
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            lifecycleGeneration &+= 1
            let host: UIViewController = parent ?? self
            let tb = resolvedTabBarController()
            let isPopping: Bool = {
                if host.isMovingFromParent || host.isBeingDismissed { return true }
                if let nav = host.navigationController {
                    return !nav.viewControllers.contains(host)
                }
                return true
            }()

            if !isPopping {
                // Child view pushed on top (e.g. Messages -> Chat stays hidden; Chat -> User reveals).
                if shouldStayHiddenOnChildPush?() == false {
                    onShouldReveal?(tb, animated)
                }
                return
            }

            if shouldStayHiddenOnPop?() == true {
                return
            }

            let revealAction = onShouldReveal
            let keepHiddenOnPop = shouldStayHiddenOnPop
            let stayHiddenOnPush = shouldStayHiddenOnChildPush

            func reconcileAfterTransition(delayNanoseconds: UInt64) {
                Task { @MainActor [weak tb] in
                    try? await Task.sleep(nanoseconds: delayNanoseconds)
                    guard keepHiddenOnPop?() != true, stayHiddenOnPush?() != true else { return }
                    revealAction?(tb, false)
                }
            }

            if let coordinator = transitionCoordinator, coordinator.isInteractive {
                // Interactive swipe-back: do NOT toggle tab bar mid-drag (avoids grey placeholder flash);
                // capture closures without `[weak self]` so rapid SwiftUI teardown cannot drop the reveal.
                coordinator.notifyWhenInteractionChanges { [weak tb] context in
                    guard !context.isCancelled else { return }
                    Task { @MainActor [weak tb] in
                        guard keepHiddenOnPop?() != true else { return }
                        revealAction?(tb, true)
                        reconcileAfterTransition(delayNanoseconds: 280_000_000)
                    }
                }
                coordinator.animate(alongsideTransition: nil) { [weak tb] context in
                    guard !context.isCancelled else { return }
                    Task { @MainActor [weak tb] in
                        guard keepHiddenOnPop?() != true else { return }
                        revealAction?(tb, false)
                    }
                }
            } else {
                revealAction?(tb, animated)
                if let coordinator = transitionCoordinator {
                    coordinator.animate(alongsideTransition: nil) { [weak tb] context in
                        guard !context.isCancelled else { return }
                        Task { @MainActor [weak tb] in
                            guard keepHiddenOnPop?() != true else { return }
                            revealAction?(tb, false)
                        }
                    }
                    reconcileAfterTransition(delayNanoseconds: 380_000_000)
                }
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            lifecycleGeneration &+= 1
            let host: UIViewController = parent ?? self
            let tb = resolvedTabBarController()
            let removed: Bool
            if host.isBeingDismissed || host.isMovingFromParent {
                removed = true
            } else if let nav = host.navigationController {
                removed = !nav.viewControllers.contains(host)
            } else {
                removed = (host.parent == nil && view.window == nil)
            }
            if removed {
                onRemovedFromStack?(tb)
            }
        }
    }
}

/// Reconciles `UITabBarController.isTabBarHidden` at the root of each tab stack so
/// interrupted zoom/push transitions can never leave a parent screen without its tab bar.
private struct RootTabBarVisibilityReconciler: UIViewControllerRepresentable {
    let isSelectedTab: Bool
    let shouldHideTabBar: Bool
    let hasHiddenSeed: Bool
    let pathCount: Int
    let onClearTabSeed: @MainActor () -> Void

    func makeUIViewController(context: Context) -> ReconcilerViewController {
        let controller = ReconcilerViewController()
        applyState(to: controller)
        return controller
    }

    func updateUIViewController(_ uiViewController: ReconcilerViewController, context: Context) {
        applyState(to: uiViewController)
        uiViewController.reconcileIfNeeded()
    }

    private func applyState(to controller: ReconcilerViewController) {
        controller.isSelectedTab = isSelectedTab
        controller.shouldHideTabBar = shouldHideTabBar
        controller.hasHiddenSeed = hasHiddenSeed
        controller.onClearTabSeed = onClearTabSeed
    }

    final class ReconcilerViewController: UIViewController {
        var isSelectedTab = false
        var shouldHideTabBar = false
        var hasHiddenSeed = false
        var onClearTabSeed: (@MainActor () -> Void)?

        private weak var cachedTabBarController: UITabBarController?
        private var reconcileTask: Task<Void, Never>?
        private var reconcileGeneration: UInt64 = 0

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            _ = resolvedTabBarController()
        }

        private func resolvedTabBarController() -> UITabBarController? {
            let found = (parent ?? self).tabBarController ?? tabBarController ?? cachedTabBarController
            if let found {
                cachedTabBarController = found
            }
            return found
        }

        private func resolvedNavigationController() -> UINavigationController? {
            if let direct = navigationController ?? parent?.navigationController {
                return direct
            }
            var queue: [UIViewController] = parent?.children ?? children
            while !queue.isEmpty {
                let candidate = queue.removeFirst()
                if let nav = candidate as? UINavigationController {
                    return nav
                }
                queue.append(contentsOf: candidate.children)
            }
            return nil
        }

        func reconcileIfNeeded() {
            guard isSelectedTab, !shouldHideTabBar else {
                reconcileGeneration &+= 1
                reconcileTask?.cancel()
                reconcileTask = nil
                return
            }

            guard let tb = resolvedTabBarController() else { return }
            let nav = resolvedNavigationController()
            let coordinator = nav?.transitionCoordinator

            guard tb.isTabBarHidden || hasHiddenSeed || coordinator != nil else {
                reconcileGeneration &+= 1
                reconcileTask?.cancel()
                reconcileTask = nil
                return
            }

            if let coordinator, coordinator.isInteractive {
                reconcileGeneration &+= 1
                let gen = reconcileGeneration
                coordinator.notifyWhenInteractionChanges { [weak self] context in
                    guard !context.isCancelled else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.reconcileGeneration == gen else { return }
                        self.revealAndScheduleConfirmation(animated: true)
                    }
                }
                return
            }

            let gen = revealAndScheduleConfirmation(animated: true)

            if let coordinator {
                coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.reconcileGeneration == gen else { return }
                        self.ensureTabBarVisibleNow(animated: false)
                    }
                }
            }
        }

        @discardableResult
        private func revealAndScheduleConfirmation(animated: Bool) -> UInt64 {
            reconcileGeneration &+= 1
            let gen = reconcileGeneration
            reconcileTask?.cancel()

            guard isSelectedTab, !shouldHideTabBar else { return gen }
            if let tb = resolvedTabBarController(), tb.isTabBarHidden {
                tb.setTabBarHidden(false, animated: animated)
            }

            reconcileTask = Task { @MainActor [weak self] in
                guard let self, self.reconcileGeneration == gen else { return }
                self.ensureTabBarVisibleNow(animated: animated)

                for delayNs in [180_000_000 as UInt64, 270_000_000 as UInt64] {
                    try? await Task.sleep(nanoseconds: delayNs)
                    guard !Task.isCancelled,
                          self.reconcileGeneration == gen,
                          self.isSelectedTab,
                          !self.shouldHideTabBar else { return }
                    self.ensureTabBarVisibleNow(animated: false)
                }
            }
            return gen
        }

        private func ensureTabBarVisibleNow(animated: Bool) {
            guard isSelectedTab, !shouldHideTabBar else { return }
            if hasHiddenSeed {
                onClearTabSeed?()
            }
            if let tb = resolvedTabBarController(), tb.isTabBarHidden {
                tb.setTabBarHidden(false, animated: animated)
            }
        }
    }
}