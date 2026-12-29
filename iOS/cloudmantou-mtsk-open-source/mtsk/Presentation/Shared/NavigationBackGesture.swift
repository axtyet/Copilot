import Combine
import SwiftUI

/// 全屏右滑返回的共享状态：手势进行中屏蔽页面点击，结束后自动恢复。
///
/// 页面持有它，并做两件事即可启用「全屏右滑返回 + 防误触」：
/// ```swift
/// @StateObject private var swipeBackGuard = SwipeBackGuard()
/// ...
/// content
///     .disableMisTouchDuringSwipeBack(swipeBackGuard)
///     .hidesNavigationBarCompat(fullScreenBack: FullScreenBackAction(
///         guardState: swipeBackGuard, fallback: { dismiss() }
///     ))
/// ```
final class SwipeBackGuard: ObservableObject {
    /// 是否正处于返回手势中。为 true 时页面应停止响应点击。
    @Published private(set) var isActive = false

    private var sequence = 0
    private var activeSequence: Int?

    /// 手势开始，返回本次滑动的令牌。
    @discardableResult
    func begin() -> Int {
        sequence += 1
        activeSequence = sequence
        isActive = true
        return sequence
    }

    /// 手势结束。只有令牌仍对应当前滑动才恢复，避免旧回调清掉新滑动的保护。
    func finish(_ token: Int) {
        guard activeSequence == token else { return }
        activeSequence = nil
        isActive = false
    }
}

/// 全屏右滑返回配置：手势结束后调用 `fallback`，滑动期间由 `guardState` 屏蔽误触。
struct FullScreenBackAction {
    let guardState: SwipeBackGuard
    let fallback: () -> Void
    /// 详情由独立全屏容器呈现时导航栈只有一个页面，手势改为直接关闭该呈现。
    var allowsRootPage = false
}

/// 返回手势实时拖动进度，供阅读器等页面复用统一手势提示胶囊（不反向依赖 Reader 模块）。
struct NavigationBackSwipeProgress: Equatable {
    let progress: CGFloat
    let isArmed: Bool
}

#if canImport(UIKit)
import UIKit

/// Keep UIKit's interactive transition and SwiftUI's navigation binding together.
/// Custom navigation bars only replace the gesture's start policy, not its target.
struct NavigationBackGesture: UIViewControllerRepresentable {
    var isEnabled = true
    /// 非空时，系统返回手势只当作「用户想返回」的信号：不 pop，改为调用它（例如先问要不要加入书架）。
    /// 用系统手势而不是自己盖一层视图，点按照常落到下面的页面上。
    var onInterceptedBack: (() -> Void)? = nil
    var interactiveClose: BookInteractiveCloseAction? = nil
    /// 页面要「隐藏」导航栏、但栏和返回键实际保留着（全透明）：iOS 26 起栏一隐藏（或没有返回键），
    /// 系统返回手势就收不到触摸。这里把栏占的安全区退回给页面，并让触摸穿过栏落到页面自己的顶栏上。
    var keepsInvisibleBar = false
    var prefersHiddenBar = false
    var isNavigationRoot = false
    var fullScreenBack: FullScreenBackAction? = nil
    var onEdgeBackDismiss: (() -> Void)? = nil
    /// 返回手势实时拖动进度（`nil` 表示手势未在进行或已结束），供阅读器复用统一手势提示胶囊。
    var onBackSwipeProgress: ((NavigationBackSwipeProgress?) -> Void)? = nil
    var backButtonAccessibilityIdentifier: String? = nil

    /// 让阅读器内的滚动 / 分页手势对系统左缘返回与模态左缘返回让权，
    /// 避免正文拖动或水平翻页把边缘侧滑吃掉；单向让权不形成环。
    @MainActor
    static func requireBackGesturesToFail(for scrollView: UIScrollView, in viewController: UIViewController) {
        let pan = scrollView.panGestureRecognizer
        if let pop = viewController.navigationController?.interactivePopGestureRecognizer {
            pan.require(toFail: pop)
        }
        var current: UIView? = viewController.view
        while let view = current {
            for gesture in view.gestureRecognizers ?? [] where gesture is UIScreenEdgePanGestureRecognizer {
                pan.require(toFail: gesture)
            }
            current = view.superview
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.allowsBack = isEnabled
        controller.onInterceptedBack = onInterceptedBack
        controller.interactiveClose = interactiveClose
        controller.keepsInvisibleBar = keepsInvisibleBar
        controller.prefersHiddenBar = prefersHiddenBar
        controller.isNavigationRoot = isNavigationRoot
        controller.fullScreenBack = fullScreenBack
        controller.onEdgeBackDismiss = onEdgeBackDismiss
        controller.onBackSwipeProgress = onBackSwipeProgress
        controller.backButtonAccessibilityIdentifier = backButtonAccessibilityIdentifier
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.allowsBack = isEnabled
        controller.onInterceptedBack = onInterceptedBack
        controller.interactiveClose = interactiveClose
        controller.keepsInvisibleBar = keepsInvisibleBar
        controller.prefersHiddenBar = prefersHiddenBar
        controller.isNavigationRoot = isNavigationRoot
        controller.fullScreenBack = fullScreenBack
        controller.onEdgeBackDismiss = onEdgeBackDismiss
        controller.onBackSwipeProgress = onBackSwipeProgress
        controller.backButtonAccessibilityIdentifier = backButtonAccessibilityIdentifier
        if !isEnabled { controller.clearBackSwipeProgress() }
        controller.applyInvisibleBar()
        controller.installIfVisible()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restoreBackButtonIdentifier()
        controller.stopObservingBar()
        controller.restoreDelegate()
        controller.restoreInsets()
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var allowsBack = true
        var onInterceptedBack: (() -> Void)?
        var interactiveClose: BookInteractiveCloseAction?
        private var activeInteractiveClose: BookInteractiveCloseAction?
        private weak var pendingPopSource: UIViewController?
        private var installations: [GestureDelegate] = []
        private var hasAppeared = false
        private var isInAppearanceCycle = false
        var keepsInvisibleBar = false
        var prefersHiddenBar = false
        var isNavigationRoot = false
        private var suppressesVisibleBar: Bool { keepsInvisibleBar || prefersHiddenBar }
        var fullScreenBack: FullScreenBackAction?
        var onEdgeBackDismiss: (() -> Void)?
        var onBackSwipeProgress: ((NavigationBackSwipeProgress?) -> Void)?
        private var lastReportedBackSwipeProgress: NavigationBackSwipeProgress?
        private weak var activeBackPan: UIPanGestureRecognizer?
        private var releaseBackSwipe: (() -> Void)?
        private var bodyBackPan: UIPanGestureRecognizer?
        private var edgeBackPan: UIScreenEdgePanGestureRecognizer?
        /// 退回安全区的是本页在导航栈里的那一层控制器（不是 SwiftUI 插进来的中间层）。
        private weak var insetHost: UIViewController?
        private var originalAdditionalTop: CGFloat?
        private var lastKnownPositiveWindowTop: CGFloat = 0
        private var hasTransferredInsetOwnership = false
        private var isApplyingBar = false
        private var barOpacityObservation: NSKeyValueObservation?
        private weak var observedBar: UINavigationBar?
        var backButtonAccessibilityIdentifier: String?
        private weak var taggedBackItemOwner: UIViewController?
        private var originalBackBarButtonIdentifier: String?
        private var createdBackBarButtonItem = false
        /// 当前是哪一页把导航栏藏成透明的：只有它能在离开时把栏恢复。
        private static let barOwners = NSMapTable<UINavigationController, Controller>.weakToWeakObjects()
        private static let insetOwners = NSMapTable<UIViewController, Controller>.weakToWeakObjects()

        /// Only the visible destination may change its navigation container.
        /// Searching the window hierarchy can select a sibling stack or a sheet.
        private var visibleNavigationController: UINavigationController? {
            guard viewIfLoaded?.window != nil,
                  let navigation = navigationController,
                  let top = navigation.topViewController else { return nil }
            var ancestor: UIViewController? = self
            while let current = ancestor {
                if current === top { return navigation }
                ancestor = current.parent
            }
            // SwiftUI can interpose a hosting controller in the containment tree.
            if let topView = top.viewIfLoaded, view.isDescendant(of: topView) {
                return navigation
            }
            return nil
        }

        override func loadView() {
            view = UIView(frame: .zero)
            view.isUserInteractionEnabled = false
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            NotificationCenter.default.addObserver(self, selector: #selector(sceneWillDeactivate(_:)),
                name: UIScene.willDeactivateNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(sceneDidActivate(_:)),
                name: UIScene.didActivateNotification, object: nil)
        }

        @objc private func sceneWillDeactivate(_ notification: Notification) {
            guard let scene = notification.object as? UIScene,
                  viewIfLoaded?.window?.windowScene === scene,
                  let navigation = visibleNavigationController,
                  suppressesVisibleBar, Self.barOwners.object(forKey: navigation) === self else { return }
            // UIKit can restore the bar opacity while taking the app switcher snapshot.
            // Hide its layer without changing the navigation bar's layout or gesture state.
            Self.setSnapshotBarHidden(true, in: navigation)
        }

        @objc private func sceneDidActivate(_ notification: Notification) {
            guard let scene = notification.object as? UIScene,
                  viewIfLoaded?.window?.windowScene === scene,
                  hasAppeared, let navigation = visibleNavigationController else { return }
            // Returning from Control Center need not trigger viewDidAppear or a
            // layout pass. UIKit can restore the bar's alpha during that interval.
            applyInvisibleBar()
            if Self.barOwners.object(forKey: navigation) === self {
                Self.setSnapshotBarHidden(false, in: navigation)
            }
            installIfVisible()
            view.setNeedsLayout()
        }

        override func viewSafeAreaInsetsDidChange() {
            super.viewSafeAreaInsetsDidChange()
            applyInvisibleBar()
        }

        override func viewWillLayoutSubviews() {
            super.viewWillLayoutSubviews()
            applyInvisibleBar()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            isInAppearanceCycle = true
            // 推入/返回动画开始前就认领导航栏，跟着转场一起变透明，不会先闪出来。
            applyInvisibleBar(alongsideTransition: true)
            navigationController?.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in
                self?.applyInvisibleBar()
                self?.installIfVisible()
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            // 取消交互返回后，页面重新出现时兜底清理被中断的手势。
            if activeBackPan?.state != .began && activeBackPan?.state != .changed { endBackSwipe() }
            hasAppeared = true
            applyInvisibleBar()
            installIfVisible()
            DispatchQueue.main.async { [weak self] in
                self?.applyInvisibleBar()
                self?.installIfVisible()
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            hasAppeared = false
            isInAppearanceCycle = false
            restoreBackButtonIdentifier()
            stopObservingBar()
            releaseBar()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            applyInvisibleBar()
            installIfVisible()
        }

        /// 栏还占着顶部：栏全透明、不接触摸（返回键得留着，系统返回手势才认）。栏是否计入本页安全区
        /// 因页而异（有的页面整体避开栏，有的不避），所以只按实测把多出的那段退掉，不按栏高硬减。
        /// 首次推入、尚未取得安全区时不动；已有补偿时则允许从 0 恢复，避免弹窗/外部打开后卡在顶部。
        /// 抵消量最多为导航栏自身高度：布局回调可能读到尚未反映 additionalSafeAreaInsets 的旧安全区，
        /// 不能把这份旧值反复当成新的栏占位，连状态栏安全区也一起扣掉。
        func applyInvisibleBar(alongsideTransition: Bool = false) {
            guard !isApplyingBar, !hasTransferredInsetOwnership, let navigation = navigationController,
                  let page = pageController(in: navigation),
                  navigation.topViewController === page else { return }
            isApplyingBar = true
            defer { isApplyingBar = false }
            if keepsInvisibleBar || insetHost === page {
                var insets = page.additionalSafeAreaInsets
                var target: CGFloat?
                if !keepsInvisibleBar {
                    target = originalAdditionalTop
                } else if let window = page.view.window,
                          window.windowScene?.activationState != .foregroundInactive,
                          window.windowScene?.activationState != .background,
                          (page.view.safeAreaInsets.top > 0 || insetHost === page) {
                    if insetHost !== page {
                        // SwiftUI can replace the bridge while keeping its page.
                        // Transfer the original baseline, never adopt a previous
                        // bridge's negative compensation as a new baseline.
                        let previous = Self.insetOwners.object(forKey: page)
                        originalAdditionalTop = previous?.originalAdditionalTop ?? insets.top
                        if let prevTop = previous?.lastKnownPositiveWindowTop, prevTop > lastKnownPositiveWindowTop {
                            lastKnownPositiveWindowTop = prevTop
                        }
                        previous?.hasTransferredInsetOwnership = true
                        previous?.stopObservingBar()
                        previous?.insetHost = nil
                        previous?.originalAdditionalTop = nil
                        insetHost = page
                        Self.insetOwners.setObject(self, forKey: page)
                    }
                    if window.safeAreaInsets.top > 0 {
                        lastKnownPositiveWindowTop = window.safeAreaInsets.top
                    } else if window.traitCollection.userInterfaceIdiom == .phone,
                              window.bounds.width > window.bounds.height {
                        // In iPhone landscape the top notch/status-bar clearance legitimately
                        // becomes zero; do not carry portrait safe-area compensation across rotation.
                        lastKnownPositiveWindowTop = 0
                    }
                    let effectiveWindowTop = max(window.safeAreaInsets.top, lastKnownPositiveWindowTop)
                    let baselineTop = originalAdditionalTop ?? 0
                    let bar = navigation.navigationBar
                    let barHeight = navigation.isNavigationBarHidden ? 0 : bar.bounds.height
                    // UIKit clamps safeAreaInsets at zero. When our negative
                    // compensation clamped the page's top inset to zero (for
                    // example when a modal sheet or status-bar transition
                    // strips the status-bar inset), temporarily restore the
                    // baseline so UIKit exposes the true uncompensated inset.
                    if page.view.safeAreaInsets.top <= 0, insets.top < 0 {
                        insets.top = 0
                        page.additionalSafeAreaInsets = insets
                        page.view.layoutIfNeeded()
                    }
                    // 根页随抽屉缩放，不能使用变换后的坐标。按实际安全区退回栏高，
                    // 避免嵌套的宿主没有为导航栏预留空间时扣掉状态栏。
                    let pageMinYInWindow = isNavigationRoot ? 0 : max(0, page.view.convert(page.view.bounds, to: window).minY - window.bounds.minY)
                    let physicalTop = max(0, effectiveWindowTop - pageMinYInWindow)
                    let systemSafeAreaTop = page.view.safeAreaInsets.top - insets.top
                    let compensation: CGFloat
                    if systemSafeAreaTop <= 0 {
                        compensation = 0
                    } else {
                        // When a modal sheet or transient status-bar update strips the
                        // status-bar inset from `page.view` while `page.view` still sits
                        // at the top of the window (`systemSafeAreaTop == barHeight`),
                        // keep the physical status-bar clearance instead of subtracting
                        // `barHeight` and collapsing `page.view.safeAreaInsets.top` to 0.
                        let maxPositiveCompensation = (!navigation.isNavigationBarHidden && pageMinYInWindow < effectiveWindowTop)
                            ? max(0, physicalTop - barHeight)
                            : 0
                        compensation = max(-barHeight, min(maxPositiveCompensation, physicalTop - systemSafeAreaTop))
                    }
                    target = baselineTop + compensation
                }
                if let target, abs(insets.top - target) > 0.5 {
                    insets.top = target
                    page.additionalSafeAreaInsets = insets
                }
                if !keepsInvisibleBar { restoreInsets() }
            }
            // 只有导航栈顶这一页能决定栏的样子（返回动画里下面那页也会收到 viewWillAppear，此时它已是栈顶）。
            guard navigation.topViewController === page else { return }
            let owners = Self.barOwners
            if keepsInvisibleBar {
                Self.setSnapshotBarHidden(false, in: navigation)
                owners.setObject(self, forKey: navigation)
                observeBarRestyling(in: navigation)
                Self.setBar(of: navigation, visible: false, alongsideTransition: alongsideTransition)
            } else if prefersHiddenBar {
                // 栈底隐藏栏页（如书架）：本页位于栈顶期间始终认领并维持栏透明；
                // 系统栏已隐藏且转场结束时物理隐藏图层，彻底阻断 iOS 26 液态玻璃 `<` 返回键残留。
                owners.setObject(self, forKey: navigation)
                observeBarRestyling(in: navigation)
                Self.setBar(of: navigation, visible: false, alongsideTransition: alongsideTransition)
                if navigation.isNavigationBarHidden && navigation.transitionCoordinator == nil {
                    Self.setSnapshotBarHidden(true, in: navigation)
                }
            } else if owners.object(forKey: navigation) != nil {
                stopObservingBar()
                owners.removeObject(forKey: navigation)
                Self.setBar(of: navigation, visible: true, alongsideTransition: alongsideTransition)
            }
        }

        /// SwiftUI may restore the bar after its own appearance/layout update.
        /// Restore the active page's transparent bar in the same frame as the
        /// restyling, before the native bar or its extra inset can be drawn.
        private func observeBarRestyling(in navigation: UINavigationController) {
            let bar = navigation.navigationBar
            guard observedBar !== bar else { return }
            observedBar = bar
            let reconcile: @MainActor () -> Void = { [weak self, weak navigation] in
                guard let self, let navigation,
                      (self.hasAppeared || self.isInAppearanceCycle),
                      self.suppressesVisibleBar,
                      Self.barOwners.object(forKey: navigation) === self else { return }
                if self.keepsInvisibleBar {
                    // 交互式侧滑返回期间 UIKit 逐帧动画导航栏 opacity；此时 KVO 抢占重置
                    // alpha 与安全区会与系统转场争帧，造成返回图标与入口图标重复、抖动、闪烁。
                    guard navigation.transitionCoordinator == nil,
                          self.visibleNavigationController === navigation else { return }
                    UIView.performWithoutAnimation {
                        self.applyInvisibleBar()
                        navigation.navigationBar.layer.removeAnimation(forKey: "opacity")
                    }
                } else {
                    guard navigation.topViewController === self.pageController(in: navigation) else { return }
                    UIView.performWithoutAnimation {
                        navigation.navigationBar.alpha = 0
                        navigation.navigationBar.layer.removeAnimation(forKey: "opacity")
                    }
                }
            }
            barOpacityObservation = bar.layer.observe(\.opacity, options: .new) { _, change in
                guard let opacity = change.newValue, opacity > 0 else { return }
                if Thread.isMainThread {
                    MainActor.assumeIsolated { reconcile() }
                } else {
                    DispatchQueue.main.async { reconcile() }
                }
            }
        }

        func stopObservingBar() {
            barOpacityObservation = nil
            observedBar = nil
        }

        private func applyBackButtonIdentifierIfNeeded(in navigation: UINavigationController) {
            guard !suppressesVisibleBar,
                  let identifier = backButtonAccessibilityIdentifier,
                  !identifier.isEmpty,
                  navigation.viewControllers.count >= 2,
                  let page = pageController(in: navigation),
                  navigation.topViewController === page else { return }
            let previous = navigation.viewControllers[navigation.viewControllers.count - 2]
            if taggedBackItemOwner !== previous
                || previous.navigationItem.backBarButtonItem?.accessibilityIdentifier != identifier {
                restoreBackButtonIdentifier()
                taggedBackItemOwner = previous
                if let existing = previous.navigationItem.backBarButtonItem {
                    originalBackBarButtonIdentifier = existing.accessibilityIdentifier
                    createdBackBarButtonItem = false
                    existing.accessibilityIdentifier = identifier
                } else {
                    let item = UIBarButtonItem(title: "", style: .plain, target: nil, action: nil)
                    item.accessibilityIdentifier = identifier
                    previous.navigationItem.backBarButtonItem = item
                    originalBackBarButtonIdentifier = nil
                    createdBackBarButtonItem = true
                }
            }
        }

        func restoreBackButtonIdentifier() {
            guard let owner = taggedBackItemOwner else { return }
            if createdBackBarButtonItem {
                owner.navigationItem.backBarButtonItem = nil
            } else {
                owner.navigationItem.backBarButtonItem?.accessibilityIdentifier = originalBackBarButtonIdentifier
            }
            taggedBackItemOwner = nil
            originalBackBarButtonIdentifier = nil
            createdBackBarButtonItem = false
        }

        func restoreInsets() {
            if let page = insetHost, let originalAdditionalTop,
               Self.insetOwners.object(forKey: page) === self {
                var insets = page.additionalSafeAreaInsets
                insets.top = originalAdditionalTop
                page.additionalSafeAreaInsets = insets
                Self.insetOwners.removeObject(forKey: page)
            }
            insetHost = nil
            originalAdditionalTop = nil
        }

        /// 离开时不立刻把栏变回来：
        /// - 栈底真隐藏栏根页（`!keepsInvisibleBar`，如书架）或首页保活透明栏根页（`isNavigationRoot`）推入新页时，
        ///   必须在目标页 `viewWillAppear` 与系统推入动画启动前同步归还导航栏，避免与 UIKit 推入转场打架导致整栏闪动；
        ///   若目标页是透明栏页，其 `viewWillAppear` 会在同一 RunLoop 周期内立刻重新认领并置透明。
        /// - 透明栏二级页（`keepsInvisibleBar == true && !isNavigationRoot`）支持可取消的交互侧滑返回，仍随转场协调器恢复并在取消时回退。
        private func releaseBar() {
            guard let navigation = navigationController,
                  Self.barOwners.object(forKey: navigation) === self else { return }
            let topIsSelf = navigation.topViewController === pageController(in: navigation)
            if (!keepsInvisibleBar || isNavigationRoot), !topIsSelf {
                UIView.performWithoutAnimation {
                    Self.barOwners.removeObject(forKey: navigation)
                    Self.setBar(of: navigation, visible: true, alongsideTransition: false)
                }
                return
            }
            if let coordinator = navigation.transitionCoordinator {
                coordinator.animate(alongsideTransition: { [weak self, weak navigation] _ in
                    guard let self, let navigation,
                          Self.barOwners.object(forKey: navigation) === self,
                          navigation.topViewController !== self.pageController(in: navigation) else { return }
                    let bar = navigation.navigationBar
                    if bar.layer.isHidden {
                        UIView.performWithoutAnimation {
                            bar.alpha = 0
                            Self.setSnapshotBarHidden(false, in: navigation)
                        }
                    }
                    bar.isUserInteractionEnabled = true
                    bar.accessibilityElementsHidden = false
                    bar.alpha = 1
                }) { [weak self, weak navigation] context in
                    guard let self, let navigation,
                          Self.barOwners.object(forKey: navigation) === self else { return }
                    if context.isCancelled || navigation.topViewController === self.pageController(in: navigation) {
                        Self.setBar(of: navigation, visible: false, alongsideTransition: false)
                        if self.prefersHiddenBar && navigation.isNavigationBarHidden {
                            Self.setSnapshotBarHidden(true, in: navigation)
                        }
                        self.observeBarRestyling(in: navigation)
                    } else {
                        Self.barOwners.removeObject(forKey: navigation)
                        Self.setBar(of: navigation, visible: true, alongsideTransition: false)
                    }
                }
            } else {
                DispatchQueue.main.async { [weak self, weak navigation] in
                    guard let self, let navigation,
                          Self.barOwners.object(forKey: navigation) === self,
                          navigation.topViewController !== self.pageController(in: navigation) else { return }
                    Self.barOwners.removeObject(forKey: navigation)
                    Self.setBar(of: navigation, visible: true, alongsideTransition: false)
                }
            }
        }

        private static func setBar(of navigation: UINavigationController, visible: Bool, alongsideTransition: Bool) {
            let bar = navigation.navigationBar
            if visible {
                setSnapshotBarHidden(false, in: navigation)
            } else {
                bar.layer.removeAnimation(forKey: "opacity")
            }
            bar.isUserInteractionEnabled = visible
            // 看不见的栏和返回键也不能让 VoiceOver 读到：页面有自己的顶栏和返回键。
            bar.accessibilityElementsHidden = !visible
            let alpha: CGFloat = visible ? 1 : 0
            if alongsideTransition, let coordinator = navigation.transitionCoordinator {
                bar.alpha = alpha
                _ = coordinator.animate(alongsideTransition: { _ in bar.alpha = alpha }) { _ in
                    if barOwners.object(forKey: navigation) != nil, !visible {
                        bar.alpha = 0
                    }
                }
                return
            }
            guard bar.alpha != alpha else { return }
            bar.alpha = alpha
        }

        private static func setSnapshotBarHidden(_ hidden: Bool, in navigation: UINavigationController) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            navigation.navigationBar.layer.isHidden = hidden
            CATransaction.commit()
        }

        private func pageController(in navigation: UINavigationController) -> UIViewController? {
            var current: UIViewController? = self
            while let candidate = current {
                if candidate.parent === navigation { return candidate }
                current = candidate.parent
            }
            return nil
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            restoreDelegate()
            // 首页根页在栈内始终维持透明栏占位，保留 `-barHeight` 避免返回侧滑窥视时顶部安全区重排跳动；
            // 若在被覆盖期间发生旋转，重新出现时 `viewWillAppear -> applyInvisibleBar` 会按新栏高刷新。
            if !isNavigationRoot {
                restoreInsets()
            }
        }

        func installIfVisible() {
            guard hasAppeared, !hasTransferredInsetOwnership else { return }
            guard let navigation = visibleNavigationController else {
                updateEdgeBackDismiss(in: nil)
                return
            }
            // 统一精简系统返回按钮，去掉「返回」文字，避免 iOS 26/27 玻璃胶囊进页时宽度重算左移。
            // 转场期间不改导航栏项，避免书源管理返回时图标宽度重算导致重复抖动。
            if navigation.transitionCoordinator == nil {
                for vc in navigation.viewControllers where vc.navigationItem.backButtonDisplayMode != .minimal {
                    vc.navigationItem.backButtonDisplayMode = .minimal
                }
                applyBackButtonIdentifierIfNeeded(in: navigation)
            }
            if let edge = navigation.interactivePopGestureRecognizer {
                install(on: edge, isContentGesture: false)
            }
            // Keep UIKit's transition targets and arbitration. No private KVC or
            // orphan pan recognizer is needed for a wider start region on iOS 26.
            // compiler(>=6.2)：旧版 Xcode 没有这个 API，应急出包时走 body back pan。
            #if compiler(>=6.2)
            if #available(iOS 26.0, *), let content = navigation.interactiveContentPopGestureRecognizer,
               !dismissesRootPage(in: navigation) {
                removeBodyBackPan()
                install(on: content, isContentGesture: true)
            } else {
                installBodyBackPan(in: navigation)
            }
            #else
            installBodyBackPan(in: navigation)
            #endif
            updateEdgeBackDismiss(in: navigation)
        }

        private func install(on gesture: UIGestureRecognizer, isContentGesture: Bool) {
            let enabled = allowsBack
            if let installed = gesture.delegate as? GestureDelegate, installed.owner === self {
                if gesture.isEnabled != enabled { gesture.isEnabled = enabled }
                return
            }
            let previous = gesture.delegate as? GestureDelegate
            let delegate = GestureDelegate(
                owner: self, gesture: gesture,
                original: previous != nil ? previous?.original : gesture.delegate,
                originalEnabled: previous?.originalEnabled ?? gesture.isEnabled,
                isContentGesture: isContentGesture
            )
            installations.removeAll { $0.gesture === gesture }
            installations.append(delegate)
            gesture.addTarget(self, action: #selector(observeInteractivePop(_:)))
            gesture.delegate = delegate
            if gesture.isEnabled != enabled { gesture.isEnabled = enabled }
        }

        private func installBodyBackPan(in navigation: UINavigationController) {
            guard allowsBack, fullScreenBack != nil else {
                removeBodyBackPan()
                return
            }
            guard bodyBackPan == nil, let body = navigation.topViewController?.viewIfLoaded else { return }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(finishBodyBack(_:)))
            pan.cancelsTouchesInView = true
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            if let edge = navigation.interactivePopGestureRecognizer {
                pan.require(toFail: edge)
            }
            if #available(iOS 26.0, *), let content = navigation.interactiveContentPopGestureRecognizer,
               dismissesRootPage(in: navigation) {
                pan.require(toFail: content)
            }
            body.addGestureRecognizer(pan)
            bodyBackPan = pan
        }

        private func removeBodyBackPan() {
            guard let pan = bodyBackPan else { return }
            if activeBackPan === pan { endBackSwipe() }
            pan.view?.removeGestureRecognizer(pan)
            bodyBackPan = nil
        }

        /// 模态根页（无导航栈或栈底唯一页）无法走系统 pop：挂载左缘手势并随 `allowsBack` 启停。
        private func edgeBackHostController(in navigation: UINavigationController? = nil) -> UIViewController? {
            if let navigation = navigation ?? visibleNavigationController {
                guard navigation.viewControllers.count <= 1 else { return nil }
                return navigation.topViewController
            }
            guard navigationController == nil, viewIfLoaded?.window != nil else { return nil }
            var current: UIViewController = self
            while let parent = current.parent { current = parent }
            return current
        }

        private func updateEdgeBackDismiss(in navigation: UINavigationController?) {
            guard onEdgeBackDismiss != nil,
                  let host = edgeBackHostController(in: navigation),
                  let hostView = host.viewIfLoaded else {
                removeEdgeBackDismiss()
                return
            }
            if let existing = edgeBackPan {
                if existing.view !== hostView {
                    existing.view?.removeGestureRecognizer(existing)
                    hostView.addGestureRecognizer(existing)
                }
                if existing.isEnabled != allowsBack { existing.isEnabled = allowsBack }
                if allowsBack { Self.applyEdgeBackPriority(in: hostView, edge: existing) }
                return
            }
            let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeBackDismiss(_:)))
            edge.edges = .left
            edge.maximumNumberOfTouches = 1
            edge.cancelsTouchesInView = true
            edge.delegate = self
            edge.isEnabled = allowsBack
            hostView.addGestureRecognizer(edge)
            Self.applyEdgeBackPriority(in: hostView, edge: edge)
            edgeBackPan = edge
        }

        private func removeEdgeBackDismiss() {
            guard let edge = edgeBackPan else { return }
            edge.view?.removeGestureRecognizer(edge)
            edgeBackPan = nil
        }

        private static func applyEdgeBackPriority(in root: UIView, edge: UIScreenEdgePanGestureRecognizer) {
            if let scroll = root as? UIScrollView {
                scroll.panGestureRecognizer.require(toFail: edge)
            }
            for child in root.subviews {
                applyEdgeBackPriority(in: child, edge: edge)
            }
        }

        func clearBackSwipeProgress() {
            updateBackSwipeProgress(nil)
        }

        private func updateBackSwipeProgress(_ progress: NavigationBackSwipeProgress?) {
            guard lastReportedBackSwipeProgress != progress else { return }
            lastReportedBackSwipeProgress = progress
            onBackSwipeProgress?(progress)
        }

        @objc private func handleEdgeBackDismiss(_ edge: UIScreenEdgePanGestureRecognizer) {
            guard allowsBack, let view = edge.view else {
                updateBackSwipeProgress(nil)
                return
            }
            let translation = edge.translation(in: view)
            let velocity = edge.velocity(in: view)
            let horizontalDominant = translation.x > abs(translation.y) * 1.2
            switch edge.state {
            case .began, .changed:
                let dx = max(0, translation.x)
                let progress = min(dx / 56, 1)
                let isArmed = horizontalDominant && (dx >= 56 || (dx >= 28 && velocity.x >= 400))
                updateBackSwipeProgress(NavigationBackSwipeProgress(progress: progress, isArmed: isArmed))
            case .ended:
                updateBackSwipeProgress(nil)
                let reached = translation.x >= 56 || (translation.x >= 28 && velocity.x >= 400)
                guard reached, horizontalDominant else { return }
                onEdgeBackDismiss?()
            case .cancelled, .failed:
                updateBackSwipeProgress(nil)
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if let edge = edgeBackPan, gestureRecognizer === edge {
                guard allowsBack, onEdgeBackDismiss != nil,
                      let host = edgeBackHostController(),
                      host.presentedViewController == nil,
                      let view = edge.view else { return false }
                let velocity = edge.velocity(in: view)
                return velocity.x > 0 && abs(velocity.x) > abs(velocity.y) * 1.2
            }
            guard let pan = bodyBackPan, gestureRecognizer === pan, let body = pan.view,
                  let navigation = visibleNavigationController, allowsBack,
                  canPerformFullScreenBack(in: navigation) else { return false }
            let initialX = pan.location(in: body).x - pan.translation(in: body).x
            let velocity = pan.velocity(in: body)
            return initialX >= 32 && velocity.x > abs(velocity.y) * 1.5
        }

        private func dismissesRootPage(in navigation: UINavigationController) -> Bool {
            fullScreenBack?.allowsRootPage == true && navigation.viewControllers.count == 1
        }

        private func canPerformFullScreenBack(in navigation: UINavigationController) -> Bool {
            canUseBackGesture(in: navigation) || (
                dismissesRootPage(in: navigation) && navigation.transitionCoordinator == nil
                    && navigation.presentedViewController == nil
                    && navigation.topViewController?.presentedViewController == nil
            )
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer === bodyBackPan && otherGestureRecognizer.view is UIScrollView
        }

        // 只在确认为返回手势后拦截点击，普通点按、长按和纵向滚动不经过这里。
        private func trackBackSwipe(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .began:
                guard let action = fullScreenBack, activeBackPan == nil,
                      isTrackedBackGesture(pan) else { return }
                let token = action.guardState.begin()
                activeBackPan = pan
                releaseBackSwipe = { action.guardState.finish(token) }
            case .ended, .cancelled, .failed:
                guard activeBackPan === pan else { return }
                endBackSwipe()
            default: break
            }
        }

        /// 本页接管的返回手势：旧系统的自建 pan，或系统的内容/边缘返回手势。
        private func isTrackedBackGesture(_ gesture: UIGestureRecognizer) -> Bool {
            if gesture === bodyBackPan { return true }
            return installations.contains { $0.gesture === gesture }
        }

        private func endBackSwipe() {
            guard let release = releaseBackSwipe else { return }
            activeBackPan = nil
            releaseBackSwipe = nil
            // 等松手事件分发完毕。系统返回被取消时，也要等页面回弹结束。
            DispatchQueue.main.async { [weak self] in
                if let coordinator = self?.navigationController?.transitionCoordinator,
                   coordinator.animate(alongsideTransition: nil, completion: { _ in release() }) { return }
                release()
            }
        }

        @objc private func finishBodyBack(_ pan: UIPanGestureRecognizer) {
            trackBackSwipe(pan)
            guard pan.state == .ended, let body = pan.view, let navigation = visibleNavigationController,
                  allowsBack, canPerformFullScreenBack(in: navigation) else { return }
            let translation = pan.translation(in: body)
            guard translation.x >= 64, translation.x > abs(translation.y) * 1.5 else { return }
            fullScreenBack?.fallback()
        }

        func restoreDelegate() {
            clearBackSwipeProgress()
            endBackSwipe()
            removeBodyBackPan()
            removeEdgeBackDismiss()
            for installation in installations {
                guard let gesture = installation.gesture else { continue }
                gesture.removeTarget(self, action: #selector(observeInteractivePop(_:)))
                guard gesture.delegate === installation else { continue }
                gesture.delegate = installation.original
                if gesture.isEnabled != installation.originalEnabled { gesture.isEnabled = installation.originalEnabled }
            }
            installations.removeAll()
        }

        @objc private func observeInteractivePop(_ gesture: UIPanGestureRecognizer) {
            trackBackSwipe(gesture)
            if onBackSwipeProgress != nil {
                switch gesture.state {
                case .began, .changed:
                    if let view = gesture.view {
                        let translation = gesture.translation(in: view)
                        let velocity = gesture.velocity(in: view)
                        let dx = max(0, translation.x)
                        let threshold = max(view.bounds.width * 0.5, 56)
                        let progress = min(dx / threshold, 1)
                        let isArmed = dx >= threshold || (dx >= 28 && velocity.x >= 400)
                        updateBackSwipeProgress(NavigationBackSwipeProgress(progress: progress, isArmed: isArmed))
                    }
                case .ended, .cancelled, .failed:
                    updateBackSwipeProgress(nil)
                default:
                    break
                }
            }
            switch gesture.state {
            case .began:
                // UIKit may update topViewController before delivering .began;
                // capture the source in the delegate before UIKit starts its pop.
                guard onInterceptedBack == nil, let action = interactiveClose,
                      let navigation = navigationController, let originalTop = pendingPopSource,
                      action.canBegin(), action.begin() else { return }
                activeInteractiveClose = action
                // UIKit may install its transition coordinator after sending
                // .began. Wait briefly for it instead of predicting success from
                // distance or velocity, which could disagree with UIKit.
                func observeOutcome(_ remaining: Int) {
                    if let coordinator = navigation.transitionCoordinator {
                        let registered = coordinator.animate(alongsideTransition: nil) { [weak self] context in
                            self?.activeInteractiveClose = nil
                            if context.isCancelled { action.cancel() } else { action.finish() }
                        }
                        if !registered {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                                self?.activeInteractiveClose = nil
                                if navigation.topViewController !== originalTop { action.finish() } else { action.cancel() }
                            }
                        }
                    } else if remaining > 0 || gesture.state == .began || gesture.state == .changed {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) {
                            observeOutcome(max(0, remaining - 1))
                        }
                    } else {
                        self.activeInteractiveClose = nil
                        if navigation.topViewController !== originalTop { action.finish() } else { action.cancel() }
                    }
                }
                DispatchQueue.main.async { observeOutcome(12) }
            case .changed:
                guard let action = activeInteractiveClose, let width = gesture.view?.bounds.width, width > 0 else { return }
                action.update(max(0, gesture.translation(in: gesture.view).x / width))
            case .cancelled, .failed:
                // The transition coordinator owns the final cancellation and
                // restores the cover after UIKit restores the reader.
                break
            default:
                break
            }
        }

        private func canUseBackGesture(in navigation: UINavigationController) -> Bool {
            allowsBack && navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
                && navigation.presentedViewController == nil && navigation.topViewController?.presentedViewController == nil
        }

        private func canBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let navigation = visibleNavigationController, canUseBackGesture(in: navigation) else { return false }
            if let pan = gesture as? UIPanGestureRecognizer {
                let velocity = pan.velocity(in: gesture.view)
                let translation = pan.translation(in: gesture.view)
                guard velocity.x > 0, translation.x >= 0, abs(velocity.x) > abs(velocity.y) * 1.2 else { return false }
            }
            pendingPopSource = navigation.topViewController
            return beginOrIntercept()
        }

        /// 方向等条件都满足之后：要拦截就通知调用方并拒绝开始，否则放行系统返回。
        func beginOrIntercept() -> Bool {
            guard let onInterceptedBack else { return true }
            DispatchQueue.main.async(execute: onInterceptedBack)
            return false
        }

        /// Each system gesture has its own delegate and original state. A covered
        /// page cannot steal them back during a late SwiftUI update or teardown.
        private final class GestureDelegate: NSObject, UIGestureRecognizerDelegate {
            weak var owner: Controller?
            weak var gesture: UIGestureRecognizer?
            weak var original: UIGestureRecognizerDelegate?
            let originalEnabled: Bool
            let isContentGesture: Bool

            init(owner: Controller, gesture: UIGestureRecognizer, original: UIGestureRecognizerDelegate?,
                 originalEnabled: Bool, isContentGesture: Bool) {
                self.owner = owner
                self.gesture = gesture
                self.original = original
                self.originalEnabled = originalEnabled
                self.isContentGesture = isContentGesture
            }

            func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
                owner?.canBegin(gestureRecognizer) == true
            }

            func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
                guard let owner, owner.allowsBack,
                      let navigation = owner.visibleNavigationController,
                      navigation.viewControllers.count > 1 else { return false }
                if isContentGesture, owner.fullScreenBack == nil {
                    guard let container = gestureRecognizer.view ?? navigation.viewIfLoaded else { return false }
                    let location = touch.location(in: container)
                    let leadingWidth = min(180, max(140, container.bounds.width * 0.38))
                    guard location.x >= 0, location.x <= leadingWidth else { return false }
                }
                return original?.gestureRecognizer?(gestureRecognizer, shouldReceive: touch) ?? true
            }

            override func responds(to selector: Selector!) -> Bool {
                super.responds(to: selector) || original?.responds(to: selector) == true
            }

            override func forwardingTarget(for selector: Selector!) -> Any? {
                if original?.responds(to: selector) == true { return original }
                return super.forwardingTarget(for: selector)
            }
        }
    }
}
#endif

extension View {
    /// 全屏右滑返回的防误触：手势进行中屏蔽本页点击，结束后自动恢复。
    /// 与 `hidesNavigationBarCompat(fullScreenBack:)` 搭配使用。
    func disableMisTouchDuringSwipeBack(_ guardState: SwipeBackGuard) -> some View {
        allowsHitTesting(!guardState.isActive)
    }

    /// Attach only to a visible reader header, so vertical reading remains scrollable.
    func readerHeaderPullDown(isEnabled: Bool, onExit: @escaping () -> Void) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: 18)
                .onEnded { value in
                    guard isEnabled,
                          value.translation.height >= 72,
                          value.translation.height > abs(value.translation.width) * 1.5 else { return }
                    onExit()
                }
        )
    }
}
