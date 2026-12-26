import SwiftUI
import UIKit

struct KazumiTabShell: View {
    @Environment(AppRouter.self) private var router
    @Environment(SettingsStore.self) private var settings
    @Environment(AppEnvironment.self) private var environment
    @State private var hasCompletedLaunchNotificationRefresh = false
    @State private var lastForegroundNotificationCheckAt: Date?

    var body: some View {
        TabView(selection: tabSelection) {
            Tab(AppDestination.popular.title, systemImage: AppDestination.popular.symbolName, value: AppDestination.popular) {
                KazumiNavigationStack(destination: .popular) { zoomNamespace in
                    PopularScreen(zoomNamespace: zoomNamespace)
                }
                .id(themeRevision)
            }
            Tab(AppDestination.timeline.title, systemImage: AppDestination.timeline.symbolName, value: AppDestination.timeline) {
                KazumiNavigationStack(destination: .timeline) { zoomNamespace in
                    TimelineScreen(zoomNamespace: zoomNamespace)
                }
                .id(themeRevision)
            }
            Tab(AppDestination.collect.title, systemImage: AppDestination.collect.symbolName, value: AppDestination.collect) {
                KazumiNavigationStack(destination: .collect) { zoomNamespace in
                    LibraryScreen(zoomNamespace: zoomNamespace)
                }
                .id(themeRevision)
            }
            Tab(AppDestination.my.title, systemImage: AppDestination.my.symbolName, value: AppDestination.my) {
                KazumiNavigationStack(destination: .my) { _ in
                    ProfileScreen()
                }
                .id(themeRevision)
            }
        }
        .tabBarMinimizeBehavior(settings.tabBarShrinkOnScroll ? .onScrollDown : .never)
        .sheet(isPresented: themeColorSheetBinding) {
            ThemeColorSheet(selection: themeColorBinding)
        }
        .task {
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            lastForegroundNotificationCheckAt = Date()
            await environment.refreshUpdateNotifications()
            hasCompletedLaunchNotificationRefresh = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
            guard hasCompletedLaunchNotificationRefresh else { return }
            let now = Date()
            if let last = lastForegroundNotificationCheckAt, now.timeIntervalSince(last) < 2.0 {
                return
            }
            lastForegroundNotificationCheckAt = now
            Task {
                await environment.refreshUpdateNotificationsOnForegroundIfNeeded()
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTrigger)
    }

    private var hapticTrigger: AppDestination? {
        settings.hapticFeedbackEnabled ? router.selectedDestination : nil
    }

    private var themeRevision: String {
        "\(settings.themeColor.id)-\(settings.oledEnhance)-\(settings.themeMode.rawValue)"
    }

    private var themeColorSheetBinding: Binding<Bool> {
        Binding(
            get: { router.isShowingThemeColorSheet },
            set: { router.isShowingThemeColorSheet = $0 }
        )
    }

    private var themeColorBinding: Binding<KazumiThemeColor> {
        Binding(
            get: { settings.themeColor },
            set: { settings.themeColor = $0 }
        )
    }

    private var tabSelection: Binding<AppDestination> {
        Binding(
            get: { router.selectedDestination },
            set: { router.selectedDestination = $0 }
        )
    }
}

private struct KazumiNavigationStack<Content: View>: View {
    let destination: AppDestination
    let content: (Namespace.ID) -> Content

    @Namespace private var zoomNamespace
    @Environment(AppRouter.self) private var router

    init(destination: AppDestination, @ViewBuilder content: @escaping (Namespace.ID) -> Content) {
        self.destination = destination
        self.content = content
    }

    var body: some View {
        NavigationStack(path: pathBinding) {
            content(zoomNamespace)
                .navigationDestination(for: AppRoute.self) { route in
                    AppRouteView(route: route, zoomNamespace: zoomNamespace)
                }
        }
    }

    private var pathBinding: Binding<[AppRoute]> {
        Binding(
            get: { router.path(for: destination) },
            set: { router.setPath($0, for: destination) }
        )
    }
}

struct AppRouteView: View {
    let route: AppRoute
    var zoomNamespace: Namespace.ID?

    var body: some View {
        switch route {
        case .bangumiInfo(let bangumiID, let zoom):
            BangumiInfoScreen(bangumiID: bangumiID, zoomNamespace: zoom ? zoomNamespace : nil)
        case .bangumiSources(let bangumiID):
            BangumiInfoScreen(bangumiID: bangumiID, opensSourcesOnEntry: true)
        case .search(let keyword):
            SearchScreen(initialKeyword: keyword, zoomNamespace: zoomNamespace)
        case .popularList(let source):
            PopularListScreen(source: source, zoomNamespace: zoomNamespace)
        case .imageSearch(let onPick):
            ImageSearchScreen(onPickKeyword: onPick)
        case .webSearchHistory:
            SearchHistoryScreen()
        case .player(
            let bangumiID,
            let episode,
            let source,
            let resumeRoad,
            let resumeFromHistory,
            let resumeRule
        ):
            PlayerScreen(
                bangumiID: bangumiID,
                episode: episode,
                source: source,
                resumeRoad: resumeRoad,
                resumeFromHistory: resumeFromHistory,
                resumeRule: resumeRule
            )
        case .pluginEditor(let ruleID):
            PluginEditorScreen(ruleID: ruleID)
        case .pluginTest(let ruleID):
            PluginTestScreen(ruleID: ruleID)
        case .pluginList:
            PluginListView()
        case .pluginShop:
            PluginShopScreen()
        case .history:
            WatchHistoryScreen()
        case .download:
            DownloadScreen()
        case .settings:
            SettingsScreen()
        case .about:
            AboutScreen()
        case .changelog:
            ChangelogScreen()
        case .logs:
            LogScreen()
        case .danmakuShield:
            DanmakuShieldScreen()
        case .syncBackup:
            SyncBackupScreen()
        case .storage:
            StorageScreen()
        case .notificationSettings:
            NotificationSettingsScreen()
        case .playerSettings:
            PlayerSettingsScreen()
        case .danmakuSettings:
            DanmakuSettingsScreen()
        case .themeSettings:
            ThemeSettingsScreen()
        case .networkSettings:
            NetworkSettingsScreen()
        case .updateSettings:
            UpdateSettingsScreen()
        case .downloadSettings:
            DownloadSettingsScreen()
        }
    }
}

