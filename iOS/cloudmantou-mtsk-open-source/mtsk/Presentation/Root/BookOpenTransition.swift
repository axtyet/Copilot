//
//  BookOpenTransition.swift
//  mtsk
//
//  书架「翻开书」转场：封面从格子里放大到全屏，再以左边为轴翻开露出阅读页；
//  从阅读页返回时倒放，封面合上后缩回原来的格子。
//
//  用 Core Animation 在窗口最上层播放，不接管 NavigationStack / 全屏模态的转场：
//  动画跑在渲染服务里，阅读页在主线程初始化时也不掉帧；iOS 15–27 行为一致。
//  系统交互式返回可同步驱动合书；不替换导航控制器的转场。
//

import SwiftUI
import Combine
#if canImport(UIKit)
import UIKit

enum BookOpenAnimationPreference {
    static let key = "bookshelf.openAnimation"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}

/// 阅读页退出时优先交给它：返回 true 表示已由书架播放合书动画并负责 pop，
/// 返回 false（或环境里没有）时阅读页照常 `dismiss()`。
struct BookCloseAction {
    let run: @MainActor () -> Bool

    @MainActor
    func callAsFunction() -> Bool { run() }
}

/// The navigation controller still owns the interactive pop. These callbacks
/// only synchronize the retained cover with its progress and final outcome.
struct BookInteractiveCloseAction {
    let canBegin: @MainActor () -> Bool
    let begin: @MainActor () -> Bool
    let update: @MainActor (CGFloat) -> Void
    let finish: @MainActor () -> Void
    let commit: @MainActor () -> Void
    let cancel: @MainActor () -> Void
}

private struct BookInteractiveCloseActionKey: EnvironmentKey {
    static let defaultValue: BookInteractiveCloseAction? = nil
}

private struct BookCloseActionKey: EnvironmentKey {
    static let defaultValue: BookCloseAction? = nil
}

extension EnvironmentValues {
    var bookInteractiveCloseAction: BookInteractiveCloseAction? {
        get { self[BookInteractiveCloseActionKey.self] }
        set { self[BookInteractiveCloseActionKey.self] = newValue }
    }

    var bookCloseAction: BookCloseAction? {
        get { self[BookCloseActionKey.self] }
        set { self[BookCloseActionKey.self] = newValue }
    }
}

// MARK: - 封面位置

/// 每个书架封面背后挂一个不可交互的 UIView 锚点；点按或返回时才现算窗口坐标，
/// 滚动时不上报任何东西。
/// 注意：`BookCoverAnchorRegistry` 本身不直接持有 `@Published`，避免 SwiftUI 在
/// `dismantleUIView` / `GraphHost.invalidate()` 拆图阶段触发 `ObservableObjectPublisher.send()`
/// 重入导致独占访问冲突崩溃；隐藏态只按 `bookID` 精准通知仍存活的 `BookCoverVisibility`。
@MainActor
final class BookCoverAnchorRegistry {
    static let shared = BookCoverAnchorRegistry()

    private struct ObserverBox {
        weak var observer: BookCoverVisibility?
    }

    private let views = NSMapTable<NSString, UIView>.strongToWeakObjects()
    private var hiddenBookIDs: Set<String> = []
    private var observers: [String: [ObjectIdentifier: ObserverBox]] = [:]

    func bind(_ observer: BookCoverVisibility, to bookID: String) {
        let observerID = ObjectIdentifier(observer)
        if observer.observedBookID == bookID,
           observers[bookID]?[observerID]?.observer === observer {
            return
        }
        if let previousBookID = observer.observedBookID, previousBookID != bookID,
           var previousGroup = observers[previousBookID] {
            previousGroup.removeValue(forKey: observerID)
            if previousGroup.isEmpty {
                observers.removeValue(forKey: previousBookID)
            } else {
                observers[previousBookID] = previousGroup
            }
        }
        observer.observedBookID = bookID
        var group = observers[bookID]?.filter { $0.value.observer != nil } ?? [:]
        group[observerID] = ObserverBox(observer: observer)
        observers[bookID] = group
        if observers.count > 64 {
            observers = observers.compactMapValues { bucket in
                let live = bucket.filter { $0.value.observer != nil }
                return live.isEmpty ? nil : live
            }
        }
    }

    func register(_ view: UIView, bookID: String) {
        views.setObject(view, forKey: bookID as NSString)
    }

    func unregister(_ view: UIView, bookID: String) {
        guard views.object(forKey: bookID as NSString) === view else { return }
        views.removeObject(forKey: bookID as NSString)
        // `unregister` 会在 `UIViewRepresentable.dismantleUIView`（GraphHost 析构期）与
        // `updateUIView` 中同步调用：此处绝不能同步发 `objectWillChange.send()`。
        if hiddenBookIDs.remove(bookID) != nil {
            scheduleObserverNotification(for: bookID)
        }
    }

    func setCoverHidden(_ hidden: Bool, bookID: String?) {
        guard let bookID else { return }
        let changed = hidden
            ? hiddenBookIDs.insert(bookID).inserted
            : (hiddenBookIDs.remove(bookID) != nil)
        guard changed else { return }
        notifyObservers(for: bookID)
    }

    func isCoverHidden(_ bookID: String) -> Bool {
        hiddenBookIDs.contains(bookID)
    }

    private func scheduleObserverNotification(for bookID: String) {
        guard let group = observers[bookID],
              group.values.contains(where: { $0.observer != nil }) else {
            observers.removeValue(forKey: bookID)
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.notifyObservers(for: bookID)
        }
    }

    private func notifyObservers(for bookID: String) {
        guard let group = observers[bookID] else { return }
        var live: [ObjectIdentifier: ObserverBox] = [:]
        var targets: [BookCoverVisibility] = []
        for (observerID, box) in group {
            if let observer = box.observer {
                live[observerID] = box
                targets.append(observer)
            }
        }
        if live.isEmpty {
            observers.removeValue(forKey: bookID)
        } else {
            observers[bookID] = live
        }
        for observer in targets {
            observer.notifyChanged()
        }
    }

    /// 承载这本书封面的导航控制器（书架所在的那一层）。
    func navigationController(of bookID: String) -> UINavigationController? {
        var responder: UIResponder? = views.object(forKey: bookID as NSString)
        while let current = responder {
            if let controller = current as? UIViewController {
                return controller.navigationController
            }
            responder = current.next
        }
        return nil
    }

    /// 封面在其窗口中的矩形；不在屏幕上（或尺寸异常）时返回 nil。
    func location(of bookID: String) -> (rect: CGRect, window: UIWindow)? {
        guard let view = views.object(forKey: bookID as NSString),
              let window = view.window,
              !view.isHidden else { return nil }
        let rect = view.convert(view.bounds, to: window)
        guard rect.width >= 8, rect.height >= 8,
              rect.minX.isFinite, rect.minY.isFinite,
              window.bounds.intersects(rect) else { return nil }
        return (rect, window)
    }
}

struct BookCoverAnchor: UIViewRepresentable {
    let bookID: String

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.bookID = bookID
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.bookID = bookID
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: ()) {
        view.bookID = nil
    }

    final class AnchorView: UIView {
        var bookID: String? {
            didSet {
                guard bookID != oldValue else { return }
                if let oldValue { BookCoverAnchorRegistry.shared.unregister(self, bookID: oldValue) }
                if let bookID { BookCoverAnchorRegistry.shared.register(self, bookID: bookID) }
            }
        }
    }
}

@MainActor
final class BookCoverVisibility: ObservableObject {
    fileprivate var observedBookID: String?

    fileprivate func notifyChanged() {
        objectWillChange.send()
    }
}

private struct BookCoverAnchorModifier: ViewModifier {
    let bookID: String
    @StateObject private var visibility = BookCoverVisibility()

    func body(content: Content) -> some View {
        BookCoverAnchorRegistry.shared.bind(visibility, to: bookID)
        return content
            .opacity(BookCoverAnchorRegistry.shared.isCoverHidden(bookID) ? 0 : 1)
            .background(BookCoverAnchor(bookID: bookID))
    }
}

extension View {
    /// 让书架转场能找到这本书的封面位置，并在顶层飞行封面动画期间自动消隐原位封面避免重影。
    func bookCoverAnchor(_ bookID: String) -> some View {
        modifier(BookCoverAnchorModifier(bookID: bookID))
    }
}

// MARK: - 动画

@MainActor
private final class BookOpenOverlayHostController: UIViewController {
    weak var sourceWindow: UIWindow?

    init(sourceWindow: UIWindow) {
        self.sourceWindow = sourceWindow
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = UIView(frame: sourceWindow?.bounds ?? .zero)
        root.backgroundColor = .clear
        root.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view = root
    }

    override var prefersStatusBarHidden: Bool {
        if let manager = sourceWindow?.windowScene?.statusBarManager {
            return manager.isStatusBarHidden
        }
        return resolvedStatusBarTarget(from: sourceWindow?.rootViewController)?.prefersStatusBarHidden ?? false
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        if let top = resolvedStatusBarTarget(from: sourceWindow?.rootViewController) {
            return top.preferredStatusBarStyle
        }
        return .default
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        topmostPresented(from: sourceWindow?.rootViewController)?.supportedInterfaceOrientations
            ?? super.supportedInterfaceOrientations
    }

    private func topmostPresented(from root: UIViewController?) -> UIViewController? {
        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }

    private func resolvedStatusBarTarget(from root: UIViewController?) -> UIViewController? {
        var current = topmostPresented(from: root)
        while let next = current?.childForStatusBarHidden ?? current?.childForStatusBarStyle {
            current = next
        }
        return current
    }
}

@MainActor
private final class BookOpenOverlayWindow: UIWindow {
    init(windowScene: UIWindowScene, covering sourceWindow: UIWindow) {
        super.init(windowScene: windowScene)
        frame = sourceWindow.frame
        windowLevel = UIWindow.Level(rawValue: sourceWindow.windowLevel.rawValue + 1)
        backgroundColor = .clear
        isOpaque = false
        tintColor = sourceWindow.tintColor
        rootViewController = BookOpenOverlayHostController(sourceWindow: sourceWindow)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled else { return nil }
        return super.hitTest(point, with: event)
    }
}

@MainActor
private final class BookCoverContainerView: UIView {
    let contentClipView = UIView()
    let shadeView = UIView()
    private let snapshotView: UIView
    private let contentAspect: CGFloat

    init(snapshot: UIView, frame: CGRect, contentAspect: CGFloat, cornerRadius: CGFloat) {
        self.snapshotView = snapshot
        self.contentAspect = contentAspect
        super.init(frame: frame)

        layer.anchorPoint = CGPoint(x: 0, y: 0.5)
        layer.isDoubleSided = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowRadius = 18
        layer.shadowOffset = CGSize(width: 0, height: 10)
        layer.shadowOpacity = 0

        contentClipView.backgroundColor = .clear
        contentClipView.layer.masksToBounds = true
        contentClipView.layer.cornerCurve = .continuous
        contentClipView.layer.cornerRadius = cornerRadius
        addSubview(contentClipView)

        snapshot.removeFromSuperview()
        snapshot.transform = .identity
        snapshot.alpha = 1
        snapshot.autoresizingMask = []
        contentClipView.addSubview(snapshot)

        shadeView.layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        shadeView.alpha = 0
        shadeView.autoresizingMask = []
        contentClipView.addSubview(shadeView)

        place(frame: frame)
        updateContentLayout(size: frame.size, cornerRadius: cornerRadius)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func place(frame: CGRect) {
        bounds = CGRect(origin: .zero, size: frame.size)
        layer.position = CGPoint(x: frame.minX, y: frame.midY)
    }

    func updateContentLayout(size: CGSize, cornerRadius: CGFloat) {
        let box = CGRect(origin: .zero, size: size)
        contentClipView.frame = box
        contentClipView.layer.cornerRadius = cornerRadius
        snapshotView.frame = BookOpenAnimator.aspectFillFrame(for: size, contentAspect: contentAspect)
        shadeView.frame = box
    }

    func detachSnapshot() {
        snapshotView.removeFromSuperview()
    }
}

@MainActor
final class BookOpenAnimator {
    static let shared = BookOpenAnimator()

    private enum Timing {
        static let shelfCornerRadius: CGFloat = 6
        static let openCornerRadius: CGFloat = 0
        static let grow: TimeInterval = 0.22
        static let swing: TimeInterval = 0.28
        static let closeSwing: TimeInterval = 0.22
        static let shrink: TimeInterval = 0.28
        static let offscreenDismiss: TimeInterval = 0.22
        static let fade: TimeInterval = 0.14
        static let anchorUnhideDelay: TimeInterval = 0.03
        static let animationRestoreCap: TimeInterval = 0.12
        /// 等不到导航转场开始时最多再等这么多帧（转场被关闭或已瞬间完成）。
        static let navigationPollFrames = 4
        /// 无论动画是否被系统打断，超过这个时间都强制收起遮罩，保证不会挡住点按。
        static let watchdog: TimeInterval = 3
    }

    private static let tiltDegrees: CGFloat = -14
    private static let openDegrees: CGFloat = -92
    private static let dimAlpha: CGFloat = 0.22
    private static let maxShadeAlpha: CGFloat = 0.34
    private static let maxCastShadowAlpha: CGFloat = 0.22
    private static let liftedShadowOpacity: Float = 0.24

    private var overlayWindow: BookOpenOverlayWindow?
    private var overlay: UIView?
    private var generation = 0
    private var onFinish: (() -> Void)?
    /// 打开时的封面截图留给返回时合书用；只保留最近一本。
    private var retainedCover: RetainedCover?
    private var interactiveClose: InteractiveClose?
    private var activeBookID: String?
    private var activeAnimators: [UIViewPropertyAnimator] = []
    private var animationSuppressionToken: Int?

    private struct InteractiveClose {
        let token: Int
        let bookID: String
        let window: UIWindow
        let cover: BookCoverContainerView
        let dimView: UIView
        let onFinish: (() -> Void)?
    }

    private struct RetainedCover {
        let bookID: String
        let appearanceBookID: String?
        let snapshot: UIView
        let originalSize: CGSize
        let shelfCornerRadius: CGFloat
        weak var window: UIWindow?
        weak var navigation: UINavigationController?

        var aspectRatio: CGFloat {
            guard originalSize.width > 0, originalSize.height > 0 else { return 60.0 / 84.0 }
            return originalSize.width / originalSize.height
        }
    }

    var isAnimating: Bool { overlay != nil }

    var canAnimate: Bool {
        BookOpenAnimationPreference.isEnabled
            && !UIAccessibility.isReduceMotionEnabled
            && UIApplication.shared.applicationState == .active
    }

    /// 保持封面原始宽高比并铺满容器（居中等比裁切超出边），避免截图拉伸变形与小图圆角三角露出。
    nonisolated static func aspectFillFrame(for containerSize: CGSize, contentAspect: CGFloat) -> CGRect {
        guard containerSize.width > 0, containerSize.height > 0,
              contentAspect.isFinite, contentAspect > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let containerAspect = containerSize.width / containerSize.height
        if containerAspect < contentAspect {
            let height = containerSize.height
            let width = height * contentAspect
            return CGRect(x: (containerSize.width - width) / 2, y: 0, width: width, height: height)
        } else {
            let width = containerSize.width
            let height = width / contentAspect
            return CGRect(x: 0, y: (containerSize.height - height) / 2, width: width, height: height)
        }
    }

    /// 播放翻开动画：封面从书架格平顺放大铺满全屏（等比裁切、圆角展开），
    /// 在完全遮蔽屏幕时无系统模态推入动画地推入阅读页，再以左侧为轴翻开露出阅读正文。
    @discardableResult
    func open(
        bookID: String,
        appearanceBookID: String? = nil,
        push: @escaping () -> Void,
        onFinish: (() -> Void)? = nil
    ) -> Bool {
        guard canAnimate, overlay == nil,
              let (rect, window) = BookCoverAnchorRegistry.shared.location(of: bookID),
              let snapshot = window.resizableSnapshotView(
                  from: rect, afterScreenUpdates: true, withCapInsets: .zero
              ) else { return false }

        let navigation = BookCoverAnchorRegistry.shared.navigationController(of: bookID)
        let aspect = rect.width > 0 && rect.height > 0 ? rect.width / rect.height : (60.0 / 84.0)
        retainedCover = RetainedCover(
            bookID: bookID,
            appearanceBookID: appearanceBookID,
            snapshot: snapshot,
            originalSize: rect.size,
            shelfCornerRadius: Timing.shelfCornerRadius,
            window: window,
            navigation: navigation
        )
        activeBookID = bookID
        BookCoverAnchorRegistry.shared.setCoverHidden(true, bookID: bookID)
        let token = beginOverlay(in: window, onFinish: onFinish)
        guard let overlay else {
            BookCoverAnchorRegistry.shared.setCoverHidden(false, bookID: bookID)
            activeBookID = nil
            return false
        }
        let bounds = overlay.bounds

        let dimView = UIView(frame: bounds)
        dimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimView.layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        dimView.alpha = 0

        let page = makePage(
            frame: rect,
            tileSize: bounds.size,
            in: window,
            cornerRadius: Timing.shelfCornerRadius,
            appearanceBookID: appearanceBookID
        )
        let cover = BookCoverContainerView(
            snapshot: snapshot,
            frame: rect,
            contentAspect: aspect,
            cornerRadius: Timing.shelfCornerRadius
        )
        overlay.addSubview(dimView)
        overlay.addSubview(page)
        overlay.addSubview(cover)

        let growAnimator = makeAnimator(
            duration: Timing.grow,
            c1: CGPoint(x: 0.22, y: 1),
            c2: CGPoint(x: 0.36, y: 1)
        ) {
            dimView.alpha = Self.dimAlpha
            page.frame = bounds
            page.layer.cornerRadius = 0
            cover.place(frame: bounds)
            cover.updateContentLayout(size: bounds.size, cornerRadius: Timing.openCornerRadius)
        }
        Self.animateShadowOpacity(
            cover.layer,
            from: 0,
            to: Self.liftedShadowOpacity,
            duration: Timing.grow,
            timingFunction: CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        )

        growAnimator.addCompletion { [weak self] _ in
            guard let self, self.generation == token else { return }
            self.pushReaderBeneathCover(
                window: window,
                navigation: navigation,
                token: token,
                push: push
            ) { [weak self] in
                guard let self, self.generation == token, let overlay = self.overlay else { return }
                let pageCastShadow = UIView(frame: overlay.bounds)
                pageCastShadow.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                pageCastShadow.layer.backgroundColor = CGColor(gray: 0, alpha: 1)
                pageCastShadow.alpha = Self.maxCastShadowAlpha
                overlay.insertSubview(pageCastShadow, belowSubview: cover)
                dimView.removeFromSuperview()
                page.removeFromSuperview()

                let swingAnimator = self.makeAnimator(
                    duration: Timing.swing,
                    c1: CGPoint(x: 0.32, y: 0),
                    c2: CGPoint(x: 0.22, y: 1)
                ) {
                    cover.layer.transform = Self.hinge(Self.openDegrees, width: overlay.bounds.width)
                    cover.shadeView.alpha = Self.maxShadeAlpha
                    pageCastShadow.alpha = 0
                }
                swingAnimator.addAnimations({
                    cover.alpha = 0
                }, delayFactor: 0.78)
                Self.animateShadowOpacity(
                    cover.layer,
                    from: Self.liftedShadowOpacity,
                    to: 0,
                    duration: Timing.swing,
                    timingFunction: CAMediaTimingFunction(controlPoints: 0.32, 0, 0.22, 1)
                )
                swingAnimator.addCompletion { [weak self] _ in
                    self?.endOverlay(token)
                }
                swingAnimator.startAnimation()
            }
        }
        growAnimator.startAnimation()
        return true
    }

    /// 播放合书动画：先截下阅读正文画面遮住退场过程，无动画 pop 后从左侧翻回封面合上，
    /// 合上瞬间无缝接续缩回书架（或就地渐隐），全程无首帧黑闪、无停顿。
    @discardableResult
    func close(bookID: String, pop: @escaping () -> Void, onFinish: (() -> Void)? = nil) -> Bool {
        guard canAnimate, overlay == nil,
              let retained = retainedCover, retained.bookID == bookID,
              let window = retained.window, window.windowScene?.activationState == .foregroundActive
        else { return false }

        let bounds = window.bounds
        let readerSnapshot = window.snapshotView(afterScreenUpdates: false)
            ?? makePage(
                frame: bounds,
                tileSize: bounds.size,
                in: window,
                cornerRadius: Timing.openCornerRadius,
                appearanceBookID: retained.appearanceBookID
            )
        readerSnapshot.frame = bounds
        readerSnapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        let navigation = retained.navigation
        activeBookID = bookID
        BookCoverAnchorRegistry.shared.setCoverHidden(true, bookID: bookID)
        let token = beginOverlay(in: window, onFinish: onFinish)
        guard let overlay else {
            BookCoverAnchorRegistry.shared.setCoverHidden(false, bookID: bookID)
            activeBookID = nil
            return false
        }

        let dimView = UIView(frame: overlay.bounds)
        dimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimView.layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        dimView.alpha = Self.dimAlpha

        let pageCastShadow = UIView(frame: overlay.bounds)
        pageCastShadow.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pageCastShadow.layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        pageCastShadow.alpha = 0

        let cover = BookCoverContainerView(
            snapshot: retained.snapshot,
            frame: overlay.bounds,
            contentAspect: retained.aspectRatio,
            cornerRadius: Timing.openCornerRadius
        )
        cover.layer.transform = Self.hinge(Self.openDegrees, width: overlay.bounds.width)
        cover.shadeView.alpha = Self.maxShadeAlpha
        cover.alpha = 0

        overlay.addSubview(dimView)
        overlay.addSubview(readerSnapshot)
        overlay.addSubview(pageCastShadow)
        overlay.addSubview(cover)

        pushReaderBeneathCover(
            window: window,
            navigation: navigation,
            token: token,
            push: pop
        ) { [weak self] in
            guard let self, self.generation == token, let overlay = self.overlay else { return }
            let closeSwing = self.makeAnimator(
                duration: Timing.closeSwing,
                c1: CGPoint(x: 0.22, y: 0),
                c2: CGPoint(x: 0.20, y: 1)
            ) {
                cover.layer.transform = CATransform3DIdentity
                cover.shadeView.alpha = 0
                pageCastShadow.alpha = Self.maxCastShadowAlpha
            }
            // SwiftUI/UIKit keyframe-style rapid fade-in across first 20% avoids edge-on sliver flicker.
            let coverFadeIn = self.makeAnimator(
                duration: Timing.closeSwing * 0.2,
                c1: CGPoint(x: 0.2, y: 0),
                c2: CGPoint(x: 0.4, y: 1)
            ) {
                cover.alpha = 1
            }
            Self.animateShadowOpacity(
                cover.layer,
                from: 0,
                to: Self.liftedShadowOpacity,
                duration: Timing.closeSwing,
                timingFunction: CAMediaTimingFunction(controlPoints: 0.22, 0, 0.20, 1)
            )
            closeSwing.addCompletion { [weak self] _ in
                guard let self, self.generation == token, self.overlay === overlay else { return }
                readerSnapshot.removeFromSuperview()
                pageCastShadow.removeFromSuperview()
                self.shrinkCoverToAnchor(
                    cover: cover,
                    dimView: dimView,
                    bookID: bookID,
                    window: window,
                    shelfCornerRadius: retained.shelfCornerRadius,
                    overlay: overlay,
                    token: token
                )
            }
            coverFadeIn.startAnimation()
            closeSwing.startAnimation()
        }
        return true
    }

    /// Save an already-visible detail cover without animating its opening.
    /// Other entry points can continue with a native pop when no anchor exists.
    func prepareCover(bookID: String) {
        guard canAnimate, overlay == nil,
              let (rect, window) = BookCoverAnchorRegistry.shared.location(of: bookID),
              let snapshot = window.resizableSnapshotView(from: rect, afterScreenUpdates: true, withCapInsets: .zero)
        else { return }
        retainedCover = RetainedCover(
            bookID: bookID,
            appearanceBookID: nil,
            snapshot: snapshot,
            originalSize: rect.size,
            shelfCornerRadius: Timing.shelfCornerRadius,
            window: window,
            navigation: BookCoverAnchorRegistry.shared.navigationController(of: bookID)
        )
    }

    func canBeginInteractiveClose(bookID: String) -> Bool {
        guard canAnimate, overlay == nil, let retained = retainedCover,
              retained.bookID == bookID, let window = retained.window,
              window.windowScene?.activationState == .foregroundActive else { return false }
        return true
    }

    /// Leave the reader visible beneath the cover while the system pop tracks
    /// the finger. The overlay does not intercept the already active gesture.
    func beginInteractiveClose(bookID: String, onFinish: (() -> Void)? = nil) -> Bool {
        guard canBeginInteractiveClose(bookID: bookID), let retained = retainedCover,
              let window = retained.window else { return false }
        activeBookID = bookID
        BookCoverAnchorRegistry.shared.setCoverHidden(true, bookID: bookID)
        let token = beginOverlay(in: window, onFinish: nil, usesWatchdog: false)
        guard let overlay else {
            BookCoverAnchorRegistry.shared.setCoverHidden(false, bookID: bookID)
            activeBookID = nil
            return false
        }
        setOverlayInteractionEnabled(false)

        let dimView = UIView(frame: overlay.bounds)
        dimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimView.layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        dimView.alpha = 0

        let cover = BookCoverContainerView(
            snapshot: retained.snapshot,
            frame: overlay.bounds,
            contentAspect: retained.aspectRatio,
            cornerRadius: Timing.openCornerRadius
        )
        cover.layer.transform = Self.hinge(Self.openDegrees, width: overlay.bounds.width)
        cover.shadeView.alpha = Self.maxShadeAlpha
        cover.alpha = 0

        overlay.addSubview(dimView)
        overlay.addSubview(cover)
        interactiveClose = InteractiveClose(
            token: token,
            bookID: bookID,
            window: window,
            cover: cover,
            dimView: dimView,
            onFinish: onFinish
        )
        return true
    }

    func updateInteractiveClose(progress: CGFloat) {
        guard let session = interactiveClose, let overlay else { return }
        let value = min(max(progress, 0), 1)
        let degrees = Self.openDegrees + (Self.tiltDegrees - Self.openDegrees) * value
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        session.cover.layer.transform = Self.hinge(degrees, width: overlay.bounds.width)
        session.cover.shadeView.alpha = Self.maxShadeAlpha * (1 - value)
        session.cover.alpha = min(max(value / 0.18, 0), 1)
        session.dimView.alpha = Self.dimAlpha * value
        CATransaction.commit()
    }

    /// Call only after UIKit confirms that its navigation transition completed.
    func finishInteractiveClose() {
        guard let session = interactiveClose, let overlay else { return }
        interactiveClose = nil
        setOverlayInteractionEnabled(true)
        let token = session.token
        onFinish = session.onFinish
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.watchdog) { [weak self] in self?.endOverlay(token) }

        let finishSwing = makeAnimator(
            duration: 0.1,
            c1: CGPoint(x: 0.22, y: 1),
            c2: CGPoint(x: 0.36, y: 1)
        ) {
            session.cover.layer.transform = CATransform3DIdentity
            session.cover.shadeView.alpha = 0
            session.cover.alpha = 1
            session.dimView.alpha = Self.dimAlpha
        }
        Self.animateShadowOpacity(
            session.cover.layer,
            from: 0,
            to: Self.liftedShadowOpacity,
            duration: 0.1,
            timingFunction: CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        )
        finishSwing.addCompletion { [weak self] _ in
            guard let self, self.generation == token else { return }
            self.shrinkInteractiveCover(session: session, overlay: overlay)
        }
        finishSwing.startAnimation()
    }

    /// Toolbar-open drags do not use UIKit's pop gesture. Snapshot current reading content,
    /// pop without system slide animation beneath the closing cover, then shrink to the anchor.
    func commitInteractiveClose(pop: @escaping () -> Void) {
        guard let session = interactiveClose, let overlay else { return }
        interactiveClose = nil
        setOverlayInteractionEnabled(true)
        let token = session.token
        onFinish = session.onFinish
        var didPop = false
        let popOnce = {
            guard !didPop else { return }
            didPop = true
            pop()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.watchdog) { [weak self] in
            guard let self, self.generation == token, self.overlay != nil else { return }
            popOnce()
            self.endOverlay(token)
        }

        let readerSnapshot = session.window.snapshotView(afterScreenUpdates: false)
        if let readerSnapshot {
            readerSnapshot.frame = overlay.bounds
            readerSnapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.insertSubview(readerSnapshot, belowSubview: session.cover)
        }

        let navigation = retainedCover?.navigation
        pushReaderBeneathCover(
            window: session.window,
            navigation: navigation,
            token: token,
            push: popOnce
        ) { [weak self] in
            guard let self, self.generation == token, self.overlay === overlay else { return }
            let closeAnim = self.makeAnimator(
                duration: Timing.fade,
                c1: CGPoint(x: 0.22, y: 1),
                c2: CGPoint(x: 0.36, y: 1)
            ) {
                session.cover.layer.transform = CATransform3DIdentity
                session.cover.shadeView.alpha = 0
                session.cover.alpha = 1
                session.dimView.alpha = Self.dimAlpha
            }
            Self.animateShadowOpacity(
                session.cover.layer,
                from: 0,
                to: Self.liftedShadowOpacity,
                duration: Timing.fade,
                timingFunction: CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            )
            closeAnim.addCompletion { [weak self] _ in
                guard let self, self.generation == token else { return }
                readerSnapshot?.removeFromSuperview()
                self.shrinkInteractiveCover(session: session, overlay: overlay)
            }
            closeAnim.startAnimation()
        }
    }

    private func shrinkInteractiveCover(session: InteractiveClose, overlay: UIView) {
        shrinkCoverToAnchor(
            cover: session.cover,
            dimView: session.dimView,
            bookID: session.bookID,
            window: session.window,
            shelfCornerRadius: retainedCover?.shelfCornerRadius ?? Timing.shelfCornerRadius,
            overlay: overlay,
            token: session.token
        )
    }

    func cancelInteractiveClose() {
        guard let session = interactiveClose, let overlay else { return }
        interactiveClose = nil
        let animator = makeAnimator(
            duration: Timing.fade,
            c1: CGPoint(x: 0.22, y: 1),
            c2: CGPoint(x: 0.36, y: 1)
        ) {
            session.cover.layer.transform = Self.hinge(Self.openDegrees, width: overlay.bounds.width)
            session.cover.shadeView.alpha = Self.maxShadeAlpha
            session.cover.alpha = 0
            session.dimView.alpha = 0
        }
        animator.addCompletion { [weak self] _ in
            BookCoverAnchorRegistry.shared.setCoverHidden(false, bookID: session.bookID)
            self?.endOverlay(session.token)
        }
        animator.startAnimation()
    }

    // MARK: - Transition & Shrink Helpers

    private func shrinkCoverToAnchor(
        cover: BookCoverContainerView,
        dimView: UIView,
        bookID: String,
        window: UIWindow,
        shelfCornerRadius: CGFloat,
        overlay: UIView,
        token: Int
    ) {
        if let target = BookCoverAnchorRegistry.shared.location(of: bookID), target.window === window {
            let rect = target.rect
            let shrink = makeAnimator(
                duration: Timing.shrink,
                c1: CGPoint(x: 0.22, y: 1),
                c2: CGPoint(x: 0.36, y: 1)
            ) {
                cover.place(frame: rect)
                cover.updateContentLayout(size: rect.size, cornerRadius: shelfCornerRadius)
                dimView.alpha = 0
            }
            Self.animateShadowOpacity(
                cover.layer,
                from: Self.liftedShadowOpacity,
                to: 0,
                duration: Timing.shrink,
                timingFunction: CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            )
            shrink.addCompletion { [weak self] _ in
                guard let self, self.generation == token else { return }
                BookCoverAnchorRegistry.shared.setCoverHidden(false, bookID: bookID)
                DispatchQueue.main.asyncAfter(deadline: .now() + Timing.anchorUnhideDelay) { [weak self] in
                    self?.endOverlay(token)
                }
            }
            shrink.startAnimation()
        } else {
            let fade = makeAnimator(
                duration: Timing.offscreenDismiss,
                c1: CGPoint(x: 0.4, y: 0),
                c2: CGPoint(x: 1, y: 1)
            ) {
                cover.alpha = 0
                cover.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
                dimView.alpha = 0
            }
            Self.animateShadowOpacity(
                cover.layer,
                from: Self.liftedShadowOpacity,
                to: 0,
                duration: Timing.offscreenDismiss,
                timingFunction: CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)
            )
            fade.addCompletion { [weak self] _ in
                guard let self, self.generation == token else { return }
                BookCoverAnchorRegistry.shared.setCoverHidden(false, bookID: bookID)
                DispatchQueue.main.asyncAfter(deadline: .now() + Timing.anchorUnhideDelay) { [weak self] in
                    self?.endOverlay(token)
                }
            }
            fade.startAnimation()
        }
    }

    private func pushReaderBeneathCover(
        window: UIWindow,
        navigation: UINavigationController?,
        token: Int,
        push: @escaping () -> Void,
        afterSettle: @escaping () -> Void
    ) {
        let before = Self.transitionState(window: window, navigation: navigation).signature
        suppressSystemAnimations(for: token)
        push()
        // Safeguard: even if no navigation signature changes, never suppress global UIKit animations past cap.
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.animationRestoreCap) { [weak self] in
            self?.restoreSystemAnimations(for: token)
        }
        afterTransitionSettles(window: window, navigation: navigation, before: before, token: token) { [weak self] in
            guard let self, self.generation == token else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.restoreSystemAnimations(for: token)
                afterSettle()
            }
        }
    }

    private func suppressSystemAnimations(for token: Int) {
        guard generation == token, animationSuppressionToken == nil, UIView.areAnimationsEnabled else { return }
        animationSuppressionToken = token
        UIView.setAnimationsEnabled(false)
    }

    private func restoreSystemAnimations(for token: Int? = nil) {
        guard let active = animationSuppressionToken else { return }
        if let token, token != active { return }
        animationSuppressionToken = nil
        UIView.setAnimationsEnabled(true)
    }

    /// 等系统把这次 push/pop（或全屏模态的弹出/收起）播完再继续：有转场就挂在它的完成回调上；
    /// 没有转场时，界面栈已经变了（瞬间完成）或等满几帧都没动静就直接继续。
    private func afterTransitionSettles(
        window: UIWindow, navigation: UINavigationController?, before: [ObjectIdentifier],
        token: Int, _ body: @escaping () -> Void
    ) {
        var polls = 0
        func check() {
            guard generation == token else { return }
            let state = Self.transitionState(window: window, navigation: navigation)
            if let coordinator = state.coordinator {
                coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    guard self?.generation == token else { return }
                    body()
                }
                return
            }
            polls += 1
            if state.signature != before || polls >= Timing.navigationPollFrames {
                body()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { check() }
        }
        DispatchQueue.main.async { check() }
    }

    /// 书架所在窗口的界面栈（导航栈 + 模态链）与正在进行的转场。
    private static func transitionState(
        window: UIWindow, navigation: UINavigationController?
    ) -> (coordinator: UIViewControllerTransitionCoordinator?, signature: [ObjectIdentifier]) {
        var coordinator = navigation?.transitionCoordinator
        var signature = navigation?.viewControllers.map(ObjectIdentifier.init) ?? []
        var current = window.rootViewController
        while let controller = current {
            signature.append(ObjectIdentifier(controller))
            if coordinator == nil { coordinator = controller.transitionCoordinator }
            current = controller.presentedViewController
        }
        return (coordinator, signature)
    }

    /// 阅读页以其他方式（系统返回手势等）离开时，丢掉留着的封面截图。
    func forgetCover(bookID: String) {
        BookCoverAnchorRegistry.shared.setCoverHidden(false, bookID: bookID)
        guard overlay == nil, retainedCover?.bookID == bookID else { return }
        retainedCover = nil
    }

    // MARK: Overlay lifecycle

    private func beginOverlay(in window: UIWindow, onFinish: (() -> Void)?, usesWatchdog: Bool = true) -> Int {
        generation &+= 1
        self.onFinish = onFinish
        let token = generation

        let containerView: UIView
        if let scene = window.windowScene {
            let hostWindow = BookOpenOverlayWindow(windowScene: scene, covering: window)
            hostWindow.isHidden = false
            hostWindow.rootViewController?.view.layoutIfNeeded()
            self.overlayWindow = hostWindow
            containerView = hostWindow.rootViewController?.view ?? hostWindow
        } else {
            let overlay = UIView(frame: window.bounds)
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.backgroundColor = .clear
            window.addSubview(overlay)
            containerView = overlay
        }

        // 动画期间吞掉点按，避免连点打开第二本或在半透明时误触阅读页。
        containerView.isUserInteractionEnabled = true
        containerView.accessibilityElementsHidden = true
        self.overlay = containerView
        if usesWatchdog {
            DispatchQueue.main.asyncAfter(deadline: .now() + Timing.watchdog) { [weak self] in
                self?.endOverlay(token)
            }
        }
        return token
    }

    private func setOverlayInteractionEnabled(_ enabled: Bool) {
        overlayWindow?.isUserInteractionEnabled = enabled
        overlay?.isUserInteractionEnabled = enabled
    }

    private func endOverlay(_ token: Int) {
        guard generation == token, let overlay else { return }
        restoreSystemAnimations()
        for animator in activeAnimators {
            animator.stopAnimation(true)
        }
        activeAnimators.removeAll()

        BookCoverAnchorRegistry.shared.setCoverHidden(false, bookID: activeBookID)
        activeBookID = nil
        overlay.layer.removeAllAnimations()
        overlay.subviews.forEach { view in
            view.layer.removeAllAnimations()
            (view as? BookCoverContainerView)?.detachSnapshot()
            view.removeFromSuperview()
        }
        if overlayWindow != nil {
            overlayWindow?.isHidden = true
            overlayWindow?.rootViewController = nil
            overlayWindow = nil
        } else {
            overlay.removeFromSuperview()
        }
        self.overlay = nil
        interactiveClose = nil
        let finished = onFinish
        onFinish = nil
        finished?()
        // 截图视图留给合书复用；transform 与层级在下次使用时重设。
        retainedCover?.snapshot.removeFromSuperview()
    }

    // MARK: Building blocks

    private func makeAnimator(
        duration: TimeInterval,
        c1: CGPoint,
        c2: CGPoint,
        animations: @escaping () -> Void
    ) -> UIViewPropertyAnimator {
        let timing = UICubicTimingParameters(controlPoint1: c1, controlPoint2: c2)
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        animator.addAnimations(animations)
        activeAnimators.append(animator)
        animator.addCompletion { [weak self, weak animator] _ in
            guard let self, let animator else { return }
            self.activeAnimators.removeAll { $0 === animator }
        }
        return animator
    }

    private static func animateShadowOpacity(
        _ layer: CALayer,
        from: Float,
        to: Float,
        duration: TimeInterval,
        timingFunction: CAMediaTimingFunction
    ) {
        let anim = CABasicAnimation(keyPath: "shadowOpacity")
        anim.fromValue = from
        anim.toValue = to
        anim.duration = duration
        anim.timingFunction = timingFunction
        anim.isRemovedOnCompletion = true
        layer.shadowOpacity = to
        layer.add(anim, forKey: "bookOpenShadowOpacity")
    }

    /// 纸页画成与当前系统明暗模式及本书/全局阅读外观匹配的主题底色/底纹，封面翻开前无缝衔接。
    private func makePage(
        frame: CGRect,
        tileSize: CGSize,
        in window: UIWindow,
        cornerRadius: CGFloat,
        appearanceBookID: String?
    ) -> UIView {
        let page = UIView(frame: frame)
        let library = ReaderAppearanceLibrary.shared
        let systemScheme = ReaderSystemAppearanceResolver.currentDisplayColorScheme(in: window)
        let scope = appearanceBookID.map {
            ReaderBookAppearanceScope(bookID: $0, systemIsDark: systemScheme == .dark)
        }
        let preferences = ReaderPreferencesStore(initialBookAppearanceScope: scope)
        let theme = library.readingTheme(for: preferences, systemScheme: systemScheme)
        page.backgroundColor = UIColor(theme.fallbackBackgroundColor)
        if let image = library.image(for: theme) {
            let style = theme.backgroundStyle ?? (theme.shouldTileImage ? .tile : .fill)
            let resolvedTileSize = (tileSize.width > 1 && tileSize.height > 1) ? tileSize : frame.size
            if style == .tile,
               let tiled = ReaderAppearanceLibrary.makeTiledBackgroundImage(
                   tile: image,
                   size: resolvedTileSize,
                   scale: window.screen.scale > 0 ? window.screen.scale : UIScreen.main.scale,
                   baseColor: UIColor(theme.fallbackBackgroundColor)
               ) {
                page.layer.contents = tiled.cgImage
                page.layer.contentsGravity = .resize
            } else {
                page.layer.contents = image.cgImage
                page.layer.contentsGravity = style == .stretch ? .resize : .resizeAspectFill
            }
        }
        page.layer.cornerCurve = .continuous
        page.layer.cornerRadius = cornerRadius
        page.layer.masksToBounds = true
        return page
    }

    /// 绕左边竖轴旋转；负角度让右边朝向读者，像翻开封面。透视距离随宽度放大，
    /// 宽屏（iPad 横屏）翻到 90° 时也不会越过视点而翻转。
    private static func hinge(_ degrees: CGFloat, width: CGFloat) -> CATransform3D {
        var transform = CATransform3DIdentity
        transform.m34 = -1 / max(width * 2.8, 800)
        return CATransform3DRotate(transform, degrees * .pi / 180, 0, 1, 0)
    }
}
#endif
