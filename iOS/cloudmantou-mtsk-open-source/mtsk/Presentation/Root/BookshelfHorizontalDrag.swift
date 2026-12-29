import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct HomeSwipeReservedFrames: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// 首页中自带横滑操作的控件上报可见区域，不额外添加手势或拦截点击。
    func reservesHomeSwipe() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: HomeSwipeReservedFrames.self, value: [proxy.frame(in: .global)])
            }
            .allowsHitTesting(false)
        }
    }
}

#if canImport(UIKit)
/// 抽屉运动控制器：只向 SwiftUI 暴露低频开合状态与命令入口，
/// 拖动过程中的 60/120Hz 偏移完全留在 UIKit 渲染层，避免逐帧触发 `RootView.body` 重算。
@MainActor
final class HomeDrawerMotionController: ObservableObject {
    enum Phase: Equatable {
        case closed, dragging, animating(open: Bool), open
    }

    let dockVisibility = HomeDockVisibility()
    private(set) var phase: Phase = .closed
    var isSettledClosed: Bool { phase == .closed }
    var isOpen: Bool { phase == .open || phase == .animating(open: true) }

    /// 仅在手势起点查询，滚动刷新时不触发首页重绘。
    var reservedSwipeFrames: [CGRect] = []
    fileprivate weak var host: HomeDrawerContainerController?

    func close(animated: Bool = true) {
        host?.setDrawerOpen(false, animated: animated)
    }

    func setPhase(_ phase: Phase) {
        self.phase = phase
    }
}

/// 传给 UIKit 抽屉容器的不可变配置快照。
struct HomeDrawerConfiguration: Equatable {
    let currentPage: HomeMode
    let orderedPages: [HomeMode]
    let isStandaloneLegacy: Bool
    let isEditingBookshelf: Bool
    let isAtRootRoute: Bool
    let isDockRouteVisible: Bool
    let usesModernWidth: Bool
    let usesPushEffect: Bool
    let reduceMotion: Bool
    let springResponse: Double
    let springDamping: Double

    static func springCurve(for animation: AppSkinAnimation) -> (response: Double, damping: Double) {
        switch animation {
        case let .spring(response, damping):
            return (response, damping)
        case let .interactiveSpring(response, damping, _):
            return (response, damping)
        case .easeInOut, .easeOut, .timingCurve:
            // 经典等定时曲线在交互式松手时改用高阻尼临界弹簧，既干脆无回弹又可衔接手势初速度。
            return (0.28, 1.0)
        }
    }
}

struct HomeDrawerSwipeCallbacks {
    let canStepBackDiscover: () -> Bool
    let onLegacyDiscoverDragChanged: (_ deltaX: CGFloat, _ pageWidth: CGFloat) -> Void
    let onLegacyDiscoverDragEnded: (_ translation: CGFloat, _ predicted: CGFloat, _ pageWidth: CGFloat, _ isCancelled: Bool) -> Void
    let onDockStepBack: (HomeMode) -> Void
}

/// 承载首页背景、抽屉与主导航栈的 UIKit 容器：
/// 全程在 UIKit / Core Animation 层驱动手势、平移/缩放、显式 `shadowPath` 与 `UITabBar.alpha`，
/// 支持随时打断与初速度弹簧衔接。
struct HomeDrawerContainer<Backdrop: View, Drawer: View, Content: View>: UIViewControllerRepresentable {
    let controller: HomeDrawerMotionController
    let configuration: HomeDrawerConfiguration
    let callbacks: HomeDrawerSwipeCallbacks
    @ViewBuilder let backdrop: () -> Backdrop
    @ViewBuilder let drawer: () -> Drawer
    @ViewBuilder let content: () -> Content

    func makeUIViewController(
        context: Context
    ) -> HomeDrawerContainerViewController<
        HomeDrawerHostedSlot<Backdrop>,
        HomeDrawerHostedSlot<Drawer>,
        HomeDrawerHostedSlot<Content>
    > {
        HomeDrawerContainerViewController(
            controller: controller,
            configuration: configuration,
            callbacks: callbacks,
            backdrop: wrap(backdrop(), environment: context.environment),
            drawer: wrap(drawer(), environment: context.environment),
            content: wrap(content(), environment: context.environment)
        )
    }

    func updateUIViewController(
        _ viewController: HomeDrawerContainerViewController<
            HomeDrawerHostedSlot<Backdrop>,
            HomeDrawerHostedSlot<Drawer>,
            HomeDrawerHostedSlot<Content>
        >,
        context: Context
    ) {
        viewController.update(
            configuration: configuration,
            callbacks: callbacks,
            backdrop: wrap(backdrop(), environment: context.environment),
            drawer: wrap(drawer(), environment: context.environment),
            content: wrap(content(), environment: context.environment)
        )
    }

    private func wrap<Slot: View>(
        _ slot: Slot,
        environment: EnvironmentValues
    ) -> HomeDrawerHostedSlot<Slot> {
        HomeDrawerHostedSlot(
            colorScheme: environment.colorScheme,
            readerSystemColorScheme: environment.readerSystemColorScheme,
            content: slot
        )
    }
}

/// 透传外层 `ReaderSystemStatusBarHost` 解析后的明暗环境，避免状态栏反色时内容子树跟着变色。
struct HomeDrawerHostedSlot<Slot: View>: View {
    let colorScheme: ColorScheme
    let readerSystemColorScheme: ColorScheme?
    let content: Slot

    var body: some View {
        content
            .environment(\.colorScheme, colorScheme)
            .environment(\.readerSystemColorScheme, readerSystemColorScheme)
    }
}

@MainActor
fileprivate protocol HomeDrawerContainerController: AnyObject {
    func setDrawerOpen(_ open: Bool, animated: Bool)
}

private enum HomeDrawerContainerMetrics {
    static let maxContentScaleReduction: CGFloat = 0.07
    static let maxContentCornerRadius: CGFloat = 30
    static let maxContentDimAlpha: CGFloat = 0.12
    static let contentShadowLeadingInset: CGFloat = 24
    static let contentShadowOpacity: Float = 0.24
    static let contentShadowRadius: CGFloat = 18
}

@MainActor
final class HomeDrawerContainerViewController<Backdrop: View, Drawer: View, Content: View>:
    UIViewController, UIGestureRecognizerDelegate, HomeDrawerContainerController
{
    private enum ActiveSwipeMode: Equatable {
        case drawer
        case legacyDiscoverDismiss
        case dockStepBack(HomeMode)
    }

    private let controller: HomeDrawerMotionController
    private var configuration: HomeDrawerConfiguration
    private var callbacks: HomeDrawerSwipeCallbacks

    private let backdropHost: UIHostingController<Backdrop>
    private let drawerHost: UIHostingController<Drawer>
    private let contentHost: UIHostingController<Content>

    private let contentStageView = UIView()
    private let contentShadowView = UIView()
    private let contentClipView = UIView()
    private let contentDimView = UIView()
    private let contentDismissTapView = UIView()

    private lazy var panGesture: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        return pan
    }()

    private var activeAnimator: UIViewPropertyAnimator?
    private var activeSwipeMode: ActiveSwipeMode?
    private var currentOffset: CGFloat = 0
    private var dragStartOffset: CGFloat = 0
    private var menuWidth: CGFloat = 320
    private var lastLayoutBounds: CGRect = .zero
    private var resignActiveObserver: NSObjectProtocol?

    init(
        controller: HomeDrawerMotionController,
        configuration: HomeDrawerConfiguration,
        callbacks: HomeDrawerSwipeCallbacks,
        backdrop: Backdrop,
        drawer: Drawer,
        content: Content
    ) {
        self.controller = controller
        self.configuration = configuration
        self.callbacks = callbacks
        self.backdropHost = UIHostingController(rootView: backdrop)
        self.drawerHost = UIHostingController(rootView: drawer)
        self.contentHost = UIHostingController(rootView: content)
        super.init(nibName: nil, bundle: nil)
    }

    override var childForStatusBarHidden: UIViewController? { contentHost }
    override var childForStatusBarStyle: UIViewController? { contentHost }
    override var childForHomeIndicatorAutoHidden: UIViewController? { contentHost }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        controller.host = self
        // 新建容器（含非悬浮栏主题重建）始终从干净关闭态起跑，避免继承旧容器的残留开合标志。
        controller.setPhase(.closed)
        controller.dockVisibility.setDrawerProgress(0)
        controller.dockVisibility.setRouteVisible(configuration.isDockRouteVisible, animated: false)

        installChildHost(backdropHost, in: view)
        installChildHost(drawerHost, in: view)

        // 右槽舞台以左上角为缩放锚点：推开时左缘贴住抽屉右缘，顶缘不动，仅右缘和底缘向内收。
        contentStageView.backgroundColor = .clear
        contentStageView.layer.anchorPoint = .zero
        view.addSubview(contentStageView)

        contentShadowView.backgroundColor = .clear
        contentShadowView.isUserInteractionEnabled = false
        contentShadowView.layer.shadowColor = UIColor.black.cgColor
        contentShadowView.layer.shadowOpacity = HomeDrawerContainerMetrics.contentShadowOpacity
        contentShadowView.layer.shadowRadius = HomeDrawerContainerMetrics.contentShadowRadius
        contentShadowView.layer.shadowOffset = CGSize(width: 4, height: 6)
        contentShadowView.alpha = 0
        contentStageView.addSubview(contentShadowView)

        contentClipView.backgroundColor = .clear
        contentClipView.layer.cornerCurve = .continuous
        contentClipView.clipsToBounds = false
        contentStageView.addSubview(contentClipView)

        installChildHost(contentHost, in: contentClipView)

        contentDimView.backgroundColor = .black
        contentDimView.alpha = 0
        contentDimView.isUserInteractionEnabled = false
        contentClipView.addSubview(contentDimView)

        contentDismissTapView.backgroundColor = .clear
        contentDismissTapView.isUserInteractionEnabled = false
        contentDismissTapView.isAccessibilityElement = false
        contentDismissTapView.accessibilityLabel = "关闭菜单"
        contentDismissTapView.accessibilityTraits = .button
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleDismissTap))
        contentDismissTapView.addGestureRecognizer(tap)
        contentStageView.addSubview(contentDismissTapView)

        drawerHost.view.isHidden = true
        drawerHost.view.accessibilityElementsHidden = true

        view.addGestureRecognizer(panGesture)

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.snapToNearestRestingStateOnInterrupt()
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let updatedMenuWidth = BookshelfDrawerPolicy.menuWidth(windowWidth: bounds.width, isModern: configuration.usesModernWidth)
        let sizeChanged = bounds != lastLayoutBounds
        let widthChanged = abs(updatedMenuWidth - menuWidth) > 0.5
        guard sizeChanged || widthChanged else { return }

        let wasOpen = currentOffset > 0.5 || controller.isOpen
        lastLayoutBounds = bounds
        menuWidth = updatedMenuWidth
        layoutSubtree(in: bounds)
        if activeSwipeMode != .drawer {
            settleImmediately(open: wasOpen)
        }
    }

    func update(
        configuration: HomeDrawerConfiguration,
        callbacks: HomeDrawerSwipeCallbacks,
        backdrop: Backdrop,
        drawer: Drawer,
        content: Content
    ) {
        let previous = self.configuration
        self.configuration = configuration
        self.callbacks = callbacks
        controller.dockVisibility.setRouteVisible(configuration.isDockRouteVisible, animated: isViewLoaded)

        backdropHost.rootView = backdrop
        drawerHost.rootView = drawer
        contentHost.rootView = content

        guard isViewLoaded else { return }

        // 进入编辑态或推入二级路由时，若抽屉仍打开或处于动画途中，立即静默收起避免残影和误触锁死。
        if (configuration.isEditingBookshelf || !configuration.isAtRootRoute),
           !controller.isSettledClosed {
            setDrawerOpen(false, animated: false)
        }

        let appearanceChanged = previous.usesModernWidth != configuration.usesModernWidth
            || previous.usesPushEffect != configuration.usesPushEffect
            || previous.reduceMotion != configuration.reduceMotion

        if appearanceChanged, view.bounds.width > 0 {
            let wasOpen = currentOffset > 0.5 || controller.isOpen
            menuWidth = BookshelfDrawerPolicy.menuWidth(windowWidth: view.bounds.width, isModern: configuration.usesModernWidth)
            if activeSwipeMode != .drawer {
                layoutSubtree(in: view.bounds)
                settleImmediately(open: wasOpen)
            }
        }
    }

    func setDrawerOpen(_ open: Bool, animated: Bool) {
        guard isViewLoaded else {
            controller.setPhase(open ? .open : .closed)
            return
        }
        if view.bounds.width > 0 {
            menuWidth = BookshelfDrawerPolicy.menuWidth(windowWidth: view.bounds.width, isModern: configuration.usesModernWidth)
        }
        if activeSwipeMode == .drawer {
            activeSwipeMode = nil
            BookshelfSwipeGate.isDrawerDragging = false
        }
        if animated {
            animateDrawer(to: open ? menuWidth : 0, velocityX: 0)
        } else {
            settleImmediately(open: open)
        }
    }

    private func settleImmediately(open: Bool) {
        stopRunningAnimator(keepCurrentPosition: false)
        currentOffset = open ? menuWidth : 0
        applyVisualState(offset: currentOffset, isSettled: true)
        syncInteractiveAccessibility(isOpen: open)
        controller.setPhase(open ? .open : .closed)
    }

    // MARK: - Layout & Visuals

    private func installChildHost<V: View>(_ child: UIHostingController<V>, in container: UIView) {
        addChild(child)
        child.view.backgroundColor = .clear
        container.addSubview(child.view)
        child.didMove(toParent: self)
    }

    private func layoutSubtree(in bounds: CGRect) {
        backdropHost.view.frame = bounds

        drawerHost.view.transform = .identity
        drawerHost.view.frame = CGRect(x: 0, y: 0, width: menuWidth, height: bounds.height)

        contentStageView.transform = .identity
        contentStageView.bounds = CGRect(origin: .zero, size: bounds.size)
        contentStageView.center = .zero

        contentShadowView.frame = bounds
        contentClipView.frame = bounds
        contentHost.view.frame = bounds
        contentDimView.frame = bounds
        contentDismissTapView.frame = bounds

        updateContentShadowPath(in: bounds)
    }

    /// 显式阴影路径从局部 `x = contentShadowLeadingInset` 起步，仅在主页右侧与底边外缘生成浮起阴影，
    /// 绝不向左投影到抽屉下方（灯下 / 夜阑液态玻璃抽屉右缘零黑线，且无整屏离屏阴影扫描）。
    private func updateContentShadowPath(in bounds: CGRect) {
        guard let rect = BookshelfDrawerPolicy.contentShadowRect(
            in: bounds,
            leadingInset: HomeDrawerContainerMetrics.contentShadowLeadingInset
        ) else {
            contentShadowView.layer.shadowPath = nil
            return
        }
        contentShadowView.layer.shadowPath = UIBezierPath(
            roundedRect: rect,
            cornerRadius: HomeDrawerContainerMetrics.maxContentCornerRadius
        ).cgPath
    }

    private func applyVisualState(offset: CGFloat, isSettled: Bool) {
        let clampedOffset = min(max(offset, 0), menuWidth)
        let progress = BookshelfDrawerPolicy.progress(offset: clampedOffset, menuWidth: menuWidth)
        let shouldHideDrawer = isSettled && clampedOffset <= 0.5

        drawerHost.view.isHidden = shouldHideDrawer
        if !shouldHideDrawer {
            drawerHost.view.transform = CGAffineTransform(translationX: clampedOffset - menuWidth, y: 0)
            drawerHost.view.alpha = min(max(clampedOffset / 8, 0), 1)
        }

        if configuration.usesPushEffect {
            let scale = configuration.reduceMotion ? 1 : (1 - HomeDrawerContainerMetrics.maxContentScaleReduction * progress)
            contentStageView.transform = CGAffineTransform(translationX: clampedOffset, y: 0)
                .scaledBy(x: scale, y: scale)
            let radius = configuration.reduceMotion ? 0 : HomeDrawerContainerMetrics.maxContentCornerRadius * progress
            contentClipView.layer.cornerRadius = radius
            contentClipView.clipsToBounds = !(isSettled && clampedOffset <= 0.5) && !configuration.reduceMotion
            contentDimView.alpha = HomeDrawerContainerMetrics.maxContentDimAlpha * progress
            contentShadowView.alpha = configuration.reduceMotion ? 0 : progress
        } else {
            contentStageView.transform = CGAffineTransform(translationX: clampedOffset, y: 0)
            contentClipView.layer.cornerRadius = 0
            contentClipView.clipsToBounds = false
            contentDimView.alpha = 0
            contentShadowView.alpha = 0
        }

        controller.dockVisibility.setDrawerProgress(progress)
    }

    private func syncInteractiveAccessibility(isOpen: Bool) {
        contentDismissTapView.isUserInteractionEnabled = isOpen
        contentDismissTapView.isAccessibilityElement = isOpen
        contentHost.view.isUserInteractionEnabled = !isOpen
        drawerHost.view.accessibilityElementsHidden = !isOpen
    }

    private static func hasActiveChildPresentation(in viewController: UIViewController) -> Bool {
        if let presented = viewController.presentedViewController, !presented.isBeingDismissed { return true }
        if let nav = viewController as? UINavigationController, nav.viewControllers.count > 1 { return true }
        return viewController.children.contains { hasActiveChildPresentation(in: $0) }
    }

    // MARK: - Gesture & Interruptible Spring Animation

    private func liveContentOffset() -> CGFloat {
        if activeAnimator != nil,
           let presentationTx = contentStageView.layer.presentation()?.affineTransform().tx {
            return min(max(presentationTx, 0), menuWidth)
        }
        return currentOffset
    }

    private func stopRunningAnimator(keepCurrentPosition: Bool) {
        guard let animator = activeAnimator else { return }
        let liveOffset = keepCurrentPosition ? liveContentOffset() : currentOffset
        animator.stopAnimation(true)
        activeAnimator = nil
        if keepCurrentPosition {
            currentOffset = liveOffset
            applyVisualState(offset: liveOffset, isSettled: false)
        }
    }

    private func snapToNearestRestingStateOnInterrupt() {
        let interruptedMode = activeSwipeMode
        activeSwipeMode = nil
        if interruptedMode != nil {
            BookshelfSwipeGate.isDrawerDragging = false
        }
        if interruptedMode == .legacyDiscoverDismiss {
            callbacks.onLegacyDiscoverDragEnded(0, 0, view.bounds.width, true)
        }
        guard interruptedMode == .drawer || activeAnimator != nil || (currentOffset > 0.5 && currentOffset < menuWidth - 0.5) else {
            return
        }
        settleImmediately(open: liveContentOffset() >= menuWidth * 0.5)
    }

    @objc private func handleDismissTap() {
        setDrawerOpen(false, animated: true)
    }

    private func resolveHorizontalSwipeMode(for offset: CGFloat) -> ActiveSwipeMode? {
        if offset >= 0.5 { return .drawer }
        switch BookshelfDrawerPolicy.rightSwipeAction(
            currentPage: configuration.currentPage,
            orderedPages: configuration.orderedPages
        ) {
        case .openDrawer:
            return .drawer
        case .stepBack(let target):
            if configuration.currentPage == .discover,
               target == .bookshelf,
               !callbacks.canStepBackDiscover() {
                return nil
            }
            if configuration.isStandaloneLegacy,
               configuration.currentPage == .discover,
               target == .bookshelf {
                return .legacyDiscoverDismiss
            }
            return .dockStepBack(target)
        }
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: view)
        let velocity = pan.velocity(in: view)
        let predictedX = translation.x + velocity.x * 0.2

        switch pan.state {
        case .began:
            let liveOffset = liveContentOffset()
            guard let mode = resolveHorizontalSwipeMode(for: liveOffset) else {
                activeSwipeMode = nil
                return
            }
            activeSwipeMode = mode
            BookshelfSwipeGate.isDrawerDragging = true
            switch mode {
            case .drawer:
                controller.setPhase(.dragging)
                stopRunningAnimator(keepCurrentPosition: true)
                dragStartOffset = currentOffset
                drawerHost.view.isHidden = false
                if configuration.usesPushEffect && !configuration.reduceMotion {
                    contentClipView.clipsToBounds = true
                }
            case .legacyDiscoverDismiss:
                callbacks.onLegacyDiscoverDragChanged(0, view.bounds.width)
            case .dockStepBack:
                break
            }

        case .changed:
            guard let mode = activeSwipeMode else { return }
            switch mode {
            case .drawer:
                let newOffset = min(max(dragStartOffset + translation.x, 0), menuWidth)
                currentOffset = newOffset
                applyVisualState(offset: newOffset, isSettled: false)
            case .legacyDiscoverDismiss:
                callbacks.onLegacyDiscoverDragChanged(translation.x, view.bounds.width)
            case .dockStepBack:
                break
            }

        case .ended, .cancelled, .failed:
            guard let mode = activeSwipeMode else {
                BookshelfSwipeGate.isDrawerDragging = false
                return
            }
            let isCancelled = pan.state != .ended
            activeSwipeMode = nil
            BookshelfSwipeGate.isDrawerDragging = false
            BookshelfSwipeGate.noteHorizontalDragEnded()

            switch mode {
            case .drawer:
                let target: CGFloat
                if isCancelled {
                    target = currentOffset >= menuWidth * 0.5 ? menuWidth : 0
                } else {
                    target = BookshelfDrawerPolicy.target(
                        width: menuWidth,
                        start: dragStartOffset,
                        translation: translation.x,
                        predicted: predictedX
                    )
                }
                animateDrawer(to: target, velocityX: isCancelled ? 0 : velocity.x)

            case .legacyDiscoverDismiss:
                callbacks.onLegacyDiscoverDragEnded(translation.x, predictedX, view.bounds.width, isCancelled)

            case .dockStepBack(let target):
                guard !isCancelled,
                      BookshelfDrawerPolicy.shouldCommitStepBack(
                          pageWidth: view.bounds.width,
                          translation: translation.x,
                          predicted: predictedX
                      ) else { return }
                callbacks.onDockStepBack(target)
            }

        default:
            break
        }
    }

    private func animateDrawer(to targetOffset: CGFloat, velocityX: CGFloat) {
        let clampedTarget = min(max(targetOffset, 0), menuWidth)
        let targetOpen = clampedTarget > 0.5
        let startOffset = liveContentOffset()

        stopRunningAnimator(keepCurrentPosition: true)
        currentOffset = startOffset
        syncInteractiveAccessibility(isOpen: targetOpen)

        if abs(clampedTarget - startOffset) < 0.5 {
            currentOffset = clampedTarget
            applyVisualState(offset: clampedTarget, isSettled: true)
            controller.setPhase(targetOpen ? .open : .closed)
            return
        }

        drawerHost.view.isHidden = false
        if configuration.usesPushEffect && !configuration.reduceMotion {
            contentClipView.clipsToBounds = true
        }

        let animator: UIViewPropertyAnimator
        if configuration.reduceMotion {
            animator = UIViewPropertyAnimator(duration: 0.14, curve: .easeOut)
        } else {
            let physics = BookshelfDrawerPolicy.springPhysics(
                response: configuration.springResponse,
                dampingFraction: configuration.springDamping,
                currentOffset: startOffset,
                targetOffset: clampedTarget,
                velocityX: velocityX
            )
            let timing = UISpringTimingParameters(
                mass: 1,
                stiffness: physics.stiffness,
                damping: physics.damping,
                initialVelocity: CGVector(dx: physics.normalizedInitialVelocity, dy: 0)
            )
            animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
        }

        animator.isInterruptible = true
        animator.isUserInteractionEnabled = true
        animator.addAnimations { [weak self] in
            self?.applyVisualState(offset: clampedTarget, isSettled: false)
        }
        animator.addCompletion { [weak self] position in
            guard let self else { return }
            guard position == .end else { return }
            self.activeAnimator = nil
            self.currentOffset = clampedTarget
            self.applyVisualState(offset: clampedTarget, isSettled: true)
            self.syncInteractiveAccessibility(isOpen: targetOpen)
            self.controller.setPhase(targetOpen ? .open : .closed)
        }

        activeAnimator = animator
        controller.setPhase(.animating(open: targetOpen))
        animator.startAnimation()
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === panGesture,
              gestureRecognizer.numberOfTouches == 0,
              let window = view.window else { return false }

        let liveOffset = liveContentOffset()
        // 抽屉打开或正在回弹途中：允许全屏任意位置接住并拖动。
        if liveOffset >= 0.5 {
            return true
        }

        guard !configuration.isEditingBookshelf,
              configuration.isAtRootRoute,
              !Self.hasActiveChildPresentation(in: contentHost),
              !BookshelfSwipeGate.isBlockingDrawer else {
            return false
        }

        let point = touch.location(in: window)
        let inReservedArea = controller.reservedSwipeFrames.contains { $0.contains(point) }
            || HomeDrawerTouchFilter.touchStartsInHorizontalScroller(touch.view)
        return BookshelfDrawerPolicy.allowsHorizontalDragStart(
            page: configuration.currentPage,
            drawerOffset: liveOffset,
            startX: point.x,
            inReservedArea: inReservedArea
        )
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panGesture else { return true }
        let liveOffset = liveContentOffset()
        if liveOffset < 0.5 {
            guard !configuration.isEditingBookshelf,
                  configuration.isAtRootRoute,
                  !Self.hasActiveChildPresentation(in: contentHost) else { return false }
        }

        let velocity = panGesture.velocity(in: view)
        var sample = CGSize(width: velocity.x, height: velocity.y)
        if hypot(sample.width, sample.height) < 10 {
            let translation = panGesture.translation(in: view)
            let length = hypot(translation.x, translation.y)
            guard length >= 2 else { return false }
            let scale = 12 / length
            sample = CGSize(width: translation.x * scale, height: translation.y * scale)
        }

        guard BookshelfDrawerPolicy.classifyDrawerDrag(
            drawerOffset: liveOffset,
            translation: sample,
            isBlockingDrawer: BookshelfSwipeGate.isBlockingDrawer
        ) == .horizontal else {
            return false
        }
        return resolveHorizontalSwipeMode(for: liveOffset) != nil
    }
}

enum HomeDrawerTouchFilter {
    /// 触摸起点是否落在会自行消费横滑的容器（发现页频道栏、筛选项、横向书单等）内：
    /// 取最近的 `UIScrollView` 祖先（含自身）按 `BookshelfDrawerPolicy.isHorizontalScroller` 判定。
    /// 最近的是纵向主滚动页或抽屉自身的纵向菜单时返回 `false`，抽屉手势照常；
    /// 书籍行 `UITableView` 是纵向操作容器，不参与判定（避免单元格取整误差把整行误判成横向滚动区）。
    static func touchStartsInHorizontalScroller(_ view: UIView?) -> Bool {
        var current = view
        while let candidate = current {
            if let scrollView = candidate as? UIScrollView {
                guard !(scrollView is UITableView) else { return false }
                return BookshelfDrawerPolicy.isHorizontalScroller(
                    contentSize: scrollView.contentSize,
                    boundsSize: scrollView.bounds.size
                )
            }
            current = candidate.superview
        }
        return false
    }
}
#endif

/// Scoped compatibility for iOS 16.0–16.3. It only touches the closest ancestor
/// scroll view; other tabs/readers keep their own scrolling policy.
struct BookshelfVerticalBounceProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.scheduleConfiguration() }
    final class Probe: UIView {
        override func didMoveToWindow() { super.didMoveToWindow(); scheduleConfiguration() }
        func scheduleConfiguration() {
            DispatchQueue.main.async { [weak self] in
                var candidate = self?.superview
                while let view = candidate {
                    if let scroll = view as? UIScrollView {
                        scroll.bounces = true
                        scroll.alwaysBounceVertical = true
                        return
                    }
                    candidate = view.superview
                }
            }
        }
    }
}

extension View {
    @ViewBuilder
    func bookshelfVerticalBounce() -> some View {
        if #available(iOS 16.4, *) { self.scrollBounceBehavior(.always, axes: .vertical) }
        else { self }
    }
}
