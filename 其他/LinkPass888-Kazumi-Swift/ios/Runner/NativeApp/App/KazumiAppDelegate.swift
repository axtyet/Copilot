import SwiftUI
import Observation
import UIKit

@main
final class KazumiAppDelegate: UIResponder, UIApplicationDelegate {
    override var canBecomeFirstResponder: Bool { true }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PlaybackLifecycleDiagnostics.processBoot()
        signal(SIGPIPE, SIG_IGN)
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        UITabBar.appearance().isHidden = false
        UITableView.appearance().backgroundColor = .clear
        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        PlaybackLifecycleDiagnostics.log("application.didBecomeActive")
        NotificationCenter.default.post(name: .kazumiAppDidBecomeActive, object: nil)
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(
            name: "Default Configuration",
            sessionRole: connectingSceneSession.role
        )
        config.sceneClass = UIWindowScene.self
        config.delegateClass = KazumiSceneDelegate.self
        return config
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        BackgroundDownloadSession.shared.handleBackgroundEvents(
            identifier: identifier,
            completionHandler: completionHandler
        )
    }
}

extension Notification.Name {
    static let kazumiAppDidBecomeActive = Notification.Name("com.linkpass.kazumi.appDidBecomeActive")

    static let kazumiDanmakuRulesChanged = Notification.Name("com.linkpass.kazumi.danmakuRulesChanged")
}

@MainActor
enum OrientationLock {
    static let appDefault: UIInterfaceOrientationMask =
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    static var mask: UIInterfaceOrientationMask = appDefault

    static func release(scene: UIWindowScene?) {
        mask = appDefault
        guard let scene else { return }
        for window in scene.windows {
            markDirty(window.rootViewController)
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: appDefault)) { @Sendable _ in }
    }

    private static func markDirty(_ controller: UIViewController?) {
        guard let controller else { return }
        controller.setNeedsUpdateOfSupportedInterfaceOrientations()
        if let presented = controller.presentedViewController {
            markDirty(presented)
        }
        if let nav = controller as? UINavigationController {
            markDirty(nav.visibleViewController)
        }
        if let tab = controller as? UITabBarController {
            markDirty(tab.selectedViewController)
        }
    }
}

extension KazumiAppDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}


// MARK: - 场景

@objc(KazumiSceneDelegate)
final class KazumiSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var environment: AppEnvironment?
    private var isDismissingForLink = false
    private var isWaitingForLinkRoot = false
    private var preparedRequestRevision: UInt?
    private weak var retiringSurface: PlayerSurfaceModel?
    private var libraryFlushBackgroundTask: UIBackgroundTaskIdentifier = .invalid

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        receive(URLContexts)
    }

    private func receive(_ contexts: Set<UIOpenURLContext>) {
        for context in contexts.sorted(by: { $0.url.absoluteString < $1.url.absoluteString }) {
            environment?.router.openURL(context.url)
        }
    }

    private func processPendingLink() {
        guard let router = environment?.router, router.pendingExternalLink != nil,
              router.isRootMounted, router.externalNavigationDeferralCount == 0,
              let host = window?.rootViewController, host.viewIfLoaded?.window != nil,
              !isDismissingForLink else { return }

        let controllers = visibleControllers(in: host)
        if let transition = controllers.compactMap(\.transitionCoordinator).first {
            isDismissingForLink = true
            transition.animate(alongsideTransition: nil) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.isDismissingForLink = false
                    self?.processPendingLink()
                }
            }
            return
        }
        guard !controllers.contains(where: { $0.isModalInPresentation }) else { return }

        if isWaitingForLinkRoot {
            guard retiringSurface?.engine == nil else {
                if let surface = retiringSurface {
                    withObservationTracking { _ = surface.engine } onChange: { [weak self] in
                        Task { @MainActor in self?.processPendingLink() }
                    }
                }
                return
            }
            let navigationControllers = controllers.compactMap { $0 as? UINavigationController }
            guard !navigationControllers.isEmpty,
                  navigationControllers.allSatisfy({ $0.viewControllers.count == 1 }) else { return }
            isWaitingForLinkRoot = false
            if preparedRequestRevision != router.externalRequestRevision {
                prepareLinkRoot(router, host: host)
            } else {
                router.finishExternalNavigation()
            }
            return
        }

        router.beginExternalNavigation()
        SourceSheetCoordinator.shared.controller?.closeSourceSearch()
        if let presenter = controllers.first(where: { $0.presentedViewController != nil }) {
            isDismissingForLink = true
            presenter.dismiss(animated: true) { [weak self] in
                SourceSheetCoordinator.shared.dismiss()
                SourceSheetCoordinator.shared.clearIfNeeded()
                self?.isDismissingForLink = false
                guard let self, let router = self.environment?.router else { return }
                self.prepareLinkRoot(router, host: host)
            }
        } else {
            SourceSheetCoordinator.shared.dismiss()
            SourceSheetCoordinator.shared.clearIfNeeded()
            prepareLinkRoot(router, host: host)
        }
    }

    private func prepareLinkRoot(_ router: AppRouter, host: UIViewController) {
        router.externalModalsDidDismiss()
        retiringSurface = PlayerAudioSession.shared.surface
        preparedRequestRevision = router.externalRequestRevision
        isWaitingForLinkRoot = true
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { _ = router.prepareExternalNavigation() }
        host.view.setNeedsLayout()
        DispatchQueue.main.async { [weak self] in self?.processPendingLink() }
    }

    private func visibleControllers(in root: UIViewController) -> [UIViewController] {
        var result = [root]
        let children: [UIViewController]
        if let tabs = root as? UITabBarController {
            children = tabs.selectedViewController.map { [$0] } ?? []
        } else if let navigation = root as? UINavigationController {
            children = navigation.visibleViewController.map { [$0] } ?? []
        } else {
            children = root.children.filter { $0.viewIfLoaded?.window != nil }
        }
        for child in children {
            result += visibleControllers(in: child)
        }
        if let presented = root.presentedViewController {
            result += visibleControllers(in: presented)
        }
        return result
    }

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        PlaybackLifecycleDiagnostics.log("scene.willConnectTo", scene: scene)
        guard let windowScene = scene as? UIWindowScene else { return }
        KazumiImageLoader.screenScale = windowScene.traitCollection.displayScale
        let window = UIWindow(windowScene: windowScene)
        let launch = AppEnvironment.makeAtLaunch()
        environment = launch.environment
        launch.environment.router.onExternalNavigationRequested = { [weak self] in
            self?.processPendingLink()
        }
        let host = RemoteControlHostingController(rootView: KazumiRootView(
            environment: launch.environment, storageFailure: launch.failure
        ))
        host.needsNavigationLayout = { [weak self] in
            guard let self, let router = self.environment?.router else { return false }
            return router.pendingExternalLink != nil || self.isWaitingForLinkRoot
        }
        host.onNavigationLayout = { [weak self] in self?.processPendingLink() }
        host.view.backgroundColor = .clear
        window.rootViewController = host
        self.window = window
        window.makeKeyAndVisible()
        receive(connectionOptions.urlContexts)

        if !NowPlayingCenter.modernSupported {
            Self.declareRemoteControlEvents(on: host)
        }
        PlaybackLifecycleDiagnostics.log(
            "scene.windowReady", scene: scene,
            details: "beginReceivingRemoteControlEvents=\(NowPlayingCenter.modernSupported ? "skipped-modern" : "called")"
        )
    }

    @MainActor
    private static func declareRemoteControlEvents(on host: UIViewController) {
        _ = host.becomeFirstResponder()
        UIApplication.shared.beginReceivingRemoteControlEvents()
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        PlaybackLifecycleDiagnostics.log("scene.willEnterForeground", scene: scene)
    }

    private func endLibraryFlushBackgroundTask() {
        guard libraryFlushBackgroundTask != .invalid else { return }
        let taskID = libraryFlushBackgroundTask
        libraryFlushBackgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(taskID)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        PlaybackLifecycleDiagnostics.log("scene.didEnterBackground", scene: scene)
        guard let library = environment?.library else { return }
        library.flush()
        endLibraryFlushBackgroundTask()
        libraryFlushBackgroundTask = UIApplication.shared.beginBackgroundTask(
            withName: "KazumiLibraryFlush"
        ) { [weak self] in
            Task { @MainActor in
                self?.endLibraryFlushBackgroundTask()
            }
        }
        Task { @MainActor [weak self] in
            await library.flushAndWait()
            self?.endLibraryFlushBackgroundTask()
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        PlaybackLifecycleDiagnostics.log("scene.willResignActive", scene: scene)
        environment?.library.flush()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        PlaybackLifecycleDiagnostics.log("scene.didBecomeActive", scene: scene)
        if let windowScene = scene as? UIWindowScene {
            KazumiImageLoader.screenScale = windowScene.traitCollection.displayScale
        }
        NotificationCenter.default.post(name: .kazumiAppDidBecomeActive, object: nil)
        processPendingLink()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        PlaybackLifecycleDiagnostics.log("scene.didDisconnect", scene: scene)
    }
}

private final class RemoteControlHostingController<Content: View>: UIHostingController<Content> {
    override var canBecomeFirstResponder: Bool { true }
    var needsNavigationLayout: (() -> Bool)?
    var onNavigationLayout: (() -> Void)?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard needsNavigationLayout?() ?? true else { return }
        onNavigationLayout?()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard onNavigationLayout != nil, needsNavigationLayout?() ?? false else { return }
        DispatchQueue.main.async { [weak self] in self?.onNavigationLayout?() }
    }
}
