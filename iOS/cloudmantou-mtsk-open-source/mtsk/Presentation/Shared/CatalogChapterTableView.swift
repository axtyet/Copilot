import SwiftUI
import UIKit

/// Imperative scroll bridge for `CatalogPageView` so "去顶部 / 去底部", active locate-current-reading,
/// and programmatic jumps cancel active inertial deceleration and scroll the underlying `UITableView` reliably.
@MainActor
final class CatalogScrollController: ObservableObject {
    fileprivate weak var coordinator: CatalogChapterTableView.Coordinator?

    func scrollToTop(animated: Bool = true) {
        coordinator?.scrollToTop(animated: animated)
    }

    func scrollToBottom(animated: Bool = true) {
        coordinator?.scrollToBottom(animated: animated)
    }

    /// Actively centers the resolved current-reading chapter row. Repeatable; cancels inertial motion,
    /// edge scroll display-link, and any pending `deferredCenter`.
    /// Returns `true` when the current chapter exists in the displayed rows and scrolling started.
    @discardableResult
    func scrollToCurrentChapter(animated: Bool = true) -> Bool {
        coordinator?.scrollToCurrentChapter(animated: animated) ?? false
    }

    /// Requests active centering of the current chapter on the next sync/layout pass where the row
    /// becomes available (for example, right after "清除搜索并定位").
    func requestCenterCurrentChapterOnNextSync(animated: Bool = true) {
        coordinator?.requestCenterCurrentChapterOnNextSync(animated: animated)
    }

    /// Resets the scroll-collapse baseline (optionally forcing the quick-action row expanded).
    func resetQuickBarScrollTracking(forceExpand: Bool = false) {
        coordinator?.resetQuickBarScrollTracking(forceExpand: forceExpand)
    }

    var isAtBottom: Bool {
        coordinator?.isAtBottom ?? false
    }
}

/// Pure scroll-direction tracker governing reader Row 2 auto-collapse/expand.
/// Excludes top inset & overscroll bounce, never collapses short lists, resets delta on reversal,
/// and notifies callers only when `isCollapsed` crosses a threshold.
struct CatalogQuickBarScrollTracker: Equatable, Sendable {
    var rowActivationOffset: CGFloat
    let collapseThreshold: CGFloat
    let expandThreshold: CGFloat

    private(set) var isCollapsed = false
    private(set) var canScroll = false
    private var lastEffectiveY: CGFloat?
    private var accumulatedDelta: CGFloat = 0

    init(
        rowActivationOffset: CGFloat = 50,
        collapseThreshold: CGFloat = 22,
        expandThreshold: CGFloat = 12
    ) {
        self.rowActivationOffset = max(0, rowActivationOffset)
        self.collapseThreshold = max(1, collapseThreshold)
        self.expandThreshold = max(1, expandThreshold)
    }

    @discardableResult
    mutating func resetBaseline(effectiveY: CGFloat? = nil, forceExpand: Bool = false) -> Bool {
        lastEffectiveY = effectiveY
        accumulatedDelta = 0
        if forceExpand, isCollapsed {
            isCollapsed = false
            return true
        }
        return false
    }

    @discardableResult
    mutating func update(
        contentOffsetY: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat,
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        isUserScroll: Bool,
        isPaused: Bool,
        forceExpand: Bool
    ) -> Bool {
        let minY = -topInset
        let maxY = max(minY, contentHeight + bottomInset - viewportHeight)
        let scrollableDistance = max(0, maxY - minY)
        canScroll = scrollableDistance > 2

        let effectiveY = min(max(contentOffsetY - minY, 0), scrollableDistance)

        if forceExpand {
            return resetBaseline(effectiveY: effectiveY, forceExpand: true)
        }
        if isPaused {
            return resetBaseline(effectiveY: effectiveY, forceExpand: false)
        }

        // Short lists never collapse Row 2; top zone (within first row) & bottom boundary always expand.
        let isShortList = scrollableDistance <= rowActivationOffset + collapseThreshold
        let nearTopZone = effectiveY < max(2, rowActivationOffset)
        let nearBottom = scrollableDistance > 2 && effectiveY >= scrollableDistance - 2
        if isShortList || nearBottom {
            return resetBaseline(effectiveY: effectiveY, forceExpand: true)
        }
        if nearTopZone {
            // Still in the first row: keep expanded and do not pre-accumulate downward collapse delta.
            return resetBaseline(effectiveY: effectiveY, forceExpand: true)
        }

        guard isUserScroll else {
            return resetBaseline(effectiveY: effectiveY, forceExpand: false)
        }
        guard let previous = lastEffectiveY else {
            lastEffectiveY = effectiveY
            return false
        }
        let dy = effectiveY - previous
        lastEffectiveY = effectiveY
        guard abs(dy) >= 0.01 else { return false }

        if (dy > 0 && accumulatedDelta < 0) || (dy < 0 && accumulatedDelta > 0) {
            accumulatedDelta = 0
        }
        accumulatedDelta += dy

        if !isCollapsed, accumulatedDelta >= collapseThreshold {
            isCollapsed = true
            accumulatedDelta = 0
            return true
        }
        if isCollapsed, accumulatedDelta <= -expandThreshold {
            isCollapsed = false
            accumulatedDelta = 0
            return true
        }
        return false
    }
}

struct CatalogEdgeTarget {
    private(set) var goesToTop = false
    private var directionStart: CGFloat?

    mutating func update(offset: CGFloat, top: CGFloat, bottom: CGFloat, isUserScrolling: Bool) {
        let position = min(max(offset, top), bottom)
        if bottom <= top + 1 || position <= top + 1 {
            goesToTop = false
        } else if position >= bottom - 1 {
            goesToTop = true
        } else if isUserScrolling, let directionStart {
            let delta = position - directionStart
            guard abs(delta) >= 4 else { return }
            goesToTop = delta < 0
        }
        directionStart = position
    }
}

/// Resolves the active chapter row ID in the displayed catalog, falling back to normalized URL + sourceID
/// match when `bookUrl` metadata drifted between the reader state and the catalog snapshot.
enum CatalogChapterIdentity {
    static func resolveCurrentChapterID(
        currentChapterID: String?,
        snapshot: ChapterCatalogSnapshot?,
        chapters: [ChapterItem]
    ) -> String? {
        guard let currentChapterID, !currentChapterID.isEmpty else { return nil }
        if let snapshot {
            if snapshot.firstOffsetByID[currentChapterID] != nil {
                return currentChapterID
            }
        } else if chapters.contains(where: { $0.id == currentChapterID }) {
            return currentChapterID
        }

        let parts = currentChapterID.components(separatedBy: "::")
        if parts.count >= 3 {
            let sourceID = parts[0]
            let rawChapterURL = parts.dropFirst(2).joined(separator: "::")
            let normalizedTarget = normalizedChapterURLMatchText(rawChapterURL)
            if !normalizedTarget.isEmpty {
                if let snapshot,
                   let match = snapshot.firstURLMatch(rawChapterURL),
                   match.sourceID == sourceID {
                    return match.id
                }
                if let match = chapters.first(where: {
                    !$0.isVolume && $0.sourceID == sourceID && normalizedChapterURLMatchText($0.url) == normalizedTarget
                }) {
                    return match.id
                }
            }
        }

        if let snapshot, let match = snapshot.firstURLMatch(currentChapterID) {
            return match.id
        }
        return nil
    }
}

/// 转场方向角色：区分当前目录页是正在推入、正在离开还是无关转场。
enum CatalogTransitionDirection: String, Equatable, Sendable {
    case none
    case incoming
    case outgoing
    case other
}

/// 纯策略：统一决定目录页当前是否处于退出/反向退回态。
enum CatalogTransitionExitPolicy {
    static func isExiting(
        isDisappearing: Bool,
        isReversingAppear: Bool,
        direction: CatalogTransitionDirection,
        isInteractive: Bool,
        isCancelled: Bool
    ) -> Bool {
        if isDisappearing || isReversingAppear { return true }
        switch direction {
        case .outgoing:
            return !isCancelled
        case .incoming:
            return isInteractive || isCancelled
        case .none, .other:
            return false
        }
    }
}

/// 页面级共享的目录转场退出状态，同时供表格容器与快捷操作栏读取。
@MainActor
final class CatalogTransitionGuard: ObservableObject {
    @Published private(set) var isExiting = false
    fileprivate weak var observer: CatalogTransitionObserver.Controller?

    var isExitingTransition: Bool {
        observer?.evaluateIsExiting() ?? isExiting
    }

    func attach(_ controller: CatalogTransitionObserver.Controller) {
        controller.guardState = self
        observer = controller
    }

    fileprivate func syncPublishedState(_ exiting: Bool) {
        if isExiting != exiting {
            isExiting = exiting
        }
    }
}

/// 零尺寸 UIKit 转场观察器，挂在目录页结构分支外层，不依赖表格是否存在。
struct CatalogTransitionObserver: UIViewControllerRepresentable {
    let guardState: CatalogTransitionGuard

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        guardState.attach(controller)
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        guardState.attach(controller)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.markDismantled()
    }

    final class Controller: UIViewController {
        weak var guardState: CatalogTransitionGuard?
        private(set) var isDisappearing = false
        private(set) var isReversingAppear = false
        private var isDismantled = false

        override func loadView() {
            view = UIView(frame: .zero)
            view.isUserInteractionEnabled = false
        }

        fileprivate func markDismantled() {
            isDismantled = true
            if guardState?.observer === self {
                guardState?.observer = nil
            }
            guardState = nil
        }

        private func resolveTransitionContext() -> (direction: CatalogTransitionDirection, isInteractive: Bool, isCancelled: Bool) {
            let nav = navigationController
            var pageVC: UIViewController = self
            if let nav {
                var candidate: UIViewController? = self
                while let current = candidate {
                    if current.parent === nav {
                        pageVC = current
                        break
                    }
                    candidate = current.parent
                }
            }
            guard let tc = transitionCoordinator ?? pageVC.transitionCoordinator ?? nav?.transitionCoordinator else {
                return (.none, false, false)
            }
            let direction: CatalogTransitionDirection
            if tc.viewController(forKey: .to) === pageVC {
                direction = .incoming
            } else if tc.viewController(forKey: .from) === pageVC {
                direction = .outgoing
            } else {
                direction = .other
            }
            return (direction, tc.isInteractive, tc.isCancelled)
        }

        func evaluateIsExiting() -> Bool {
            let snapshot = resolveTransitionContext()
            return CatalogTransitionExitPolicy.isExiting(
                isDisappearing: isDisappearing,
                isReversingAppear: isReversingAppear,
                direction: snapshot.direction,
                isInteractive: snapshot.isInteractive,
                isCancelled: snapshot.isCancelled
            )
        }

        func handleAppearInteractionChanged(isInteractive: Bool, isCancelled: Bool) {
            guard !isDismantled else { return }
            isReversingAppear = isInteractive || isCancelled
            guardState?.syncPublishedState(evaluateIsExiting())
        }

        func handleAppearTransitionEnd(isCancelled: Bool) {
            guard !isDismantled else { return }
            if !isCancelled {
                isDisappearing = false
                isReversingAppear = false
            }
            guardState?.syncPublishedState(evaluateIsExiting())
        }

        func handleDisappearStart(isInteractive: Bool) {
            guard !isDismantled else { return }
            isDisappearing = true
            guardState?.syncPublishedState(true)
        }

        func handleDisappearInteractionChanged(isInteractive: Bool, isCancelled: Bool) {
            guard !isDismantled else { return }
            if !isInteractive && isCancelled {
                isDisappearing = false
                isReversingAppear = false
            }
            guardState?.syncPublishedState(evaluateIsExiting())
        }

        func handleDisappearTransitionEnd(isCancelled: Bool) {
            guard !isDismantled else { return }
            if isCancelled {
                isDisappearing = false
                isReversingAppear = false
            }
            guardState?.syncPublishedState(evaluateIsExiting())
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            let tc = transitionCoordinator ?? parent?.transitionCoordinator ?? navigationController?.transitionCoordinator
            if tc?.isInteractive != true {
                isDisappearing = false
                isReversingAppear = false
            }
            guardState?.syncPublishedState(evaluateIsExiting())
            tc?.notifyWhenInteractionChanges { [weak self] context in
                self?.handleAppearInteractionChanged(isInteractive: context.isInteractive, isCancelled: context.isCancelled)
            }
            tc?.animate(alongsideTransition: nil) { [weak self] context in
                self?.handleAppearTransitionEnd(isCancelled: context.isCancelled)
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            isDisappearing = false
            isReversingAppear = false
            guardState?.syncPublishedState(false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            let tc = transitionCoordinator ?? parent?.transitionCoordinator ?? navigationController?.transitionCoordinator
            handleDisappearStart(isInteractive: tc?.isInteractive == true)
            tc?.notifyWhenInteractionChanges { [weak self] context in
                self?.handleDisappearInteractionChanged(isInteractive: context.isInteractive, isCancelled: context.isCancelled)
            }
            tc?.animate(alongsideTransition: nil) { [weak self] context in
                self?.handleDisappearTransitionEnd(isCancelled: context.isCancelled)
            }
        }
    }
}

/// Visual text-color role for classic catalog rows.
enum CatalogClassicRowTextTone: Equatable, Sendable {
    case current
    case primary
    case cached
    case unread

    static func resolve(
        isCurrent: Bool,
        isVolume: Bool,
        isRead: Bool,
        isCached: Bool,
        hasProgress: Bool
    ) -> Self {
        if isCurrent { return .current }
        if isVolume || isRead { return .primary }
        if isCached { return .cached }
        if !hasProgress { return .primary }
        return .unread
    }
}

/// UIKit-backed catalog chapter list providing synchronous, exact current-chapter centering across
/// variable-height rows and animated drawer/push presentations.
struct CatalogChapterTableView: UIViewRepresentable {
    let rows: [ChapterCatalogSnapshot.Row]
    let chapters: [ChapterItem]
    let snapshot: ChapterCatalogSnapshot?
    let generationKey: AnyHashable
    let resolvedCurrentChapterID: String?
    let cachedChapterIDs: Set<String>
    let currentIndex: Int?
    let hasVolumes: Bool
    let isInk: Bool
    /// 灯下的系统字体平纸行（CatalogDengxiaChapterCell）；为 false 时按 isInk 选纸墨 / 经典行。
    var usesPaperRows: Bool = false
    let isReversed: Bool
    let isSearchActive: Bool
    let isVisible: Bool
    let isLoading: Bool
    let conversionMode: Int
    let accentColor: Color
    let controller: CatalogScrollController
    let onSelectChapter: (ChapterItem) -> Void
    let onRefresh: (() -> Void)?
    let onEdgeTargetChange: (Bool) -> Void
    /// Unified continuous numbering, overlay top spacing, and quick-bar scroll collapse callbacks.
    let displayNumbersByOffset: [Int?]
    var topOverlayInset: CGFloat = 0
    var isInteractiveDismissing: Bool = false
    var transitionGuard: CatalogTransitionGuard? = nil
    var onQuickBarCollapsedChange: ((Bool) -> Void)? = nil
    var onCanScrollChange: ((Bool) -> Void)? = nil
    #if DEBUG
    var onCurrentRowFrameChange: ((CGRect?) -> Void)? = nil
    #endif

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> CatalogTableContainerView {
        let container = CatalogTableContainerView()
        let tableView = container.tableView
        tableView.backgroundColor = (isInk || usesPaperRows) ? InkPaper.uiCanvas : AppSkinPalette.active.ui(.pageCanvas)
        container.backgroundColor = tableView.backgroundColor
        tableView.separatorStyle = .none
        tableView.cellLayoutMarginsFollowReadableWidth = false
        tableView.keyboardDismissMode = .onDrag
        tableView.showsVerticalScrollIndicator = true
        tableView.register(CatalogClassicChapterCell.self, forCellReuseIdentifier: CatalogClassicChapterCell.reuseIdentifier)
        tableView.register(CatalogInkChapterCell.self, forCellReuseIdentifier: CatalogInkChapterCell.reuseIdentifier)
        tableView.register(CatalogDengxiaChapterCell.self, forCellReuseIdentifier: CatalogDengxiaChapterCell.reuseIdentifier)

        let coordinator = context.coordinator
        coordinator.tableView = tableView
        coordinator.controller = controller
        controller.coordinator = coordinator
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        container.onLayout = { [weak coordinator] in
            coordinator?.handleTableLayoutPass()
        }
        container.shouldBlockInteraction = { [weak coordinator] in
            coordinator?.isInteractionBlocked ?? false
        }
        coordinator.configureRefreshControl(on: tableView, hasRefresh: onRefresh != nil)
        coordinator.sync(from: self, dynamicTypeSize: dynamicTypeSize, isInitial: true)
        return container
    }

    func updateUIView(_ container: CatalogTableContainerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.controller = controller
        controller.coordinator = coordinator
        container.shouldBlockInteraction = { [weak coordinator] in
            coordinator?.isInteractionBlocked ?? false
        }
        let bgColor = (isInk || usesPaperRows) ? InkPaper.uiCanvas : AppSkinPalette.active.ui(.pageCanvas)
        if container.backgroundColor != bgColor {
            container.backgroundColor = bgColor
            container.tableView.backgroundColor = bgColor
        }
        coordinator.sync(from: self, dynamicTypeSize: dynamicTypeSize, isInitial: false)
        coordinator.configureRefreshControl(on: container.tableView, hasRefresh: onRefresh != nil)
    }

    static func dismantleUIView(_ container: CatalogTableContainerView, coordinator: Coordinator) {
        container.shouldBlockInteraction = nil
        coordinator.cancelDeferredWork()
    }

    @MainActor
    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        struct TriggerState: Equatable {
            let generationKey: AnyHashable
            let isReversed: Bool
            let resolvedCurrentChapterID: String?
            let isSearchActive: Bool
            let isVisible: Bool
        }

        struct SettledKey: Equatable {
            let trigger: TriggerState
            let boundsSize: CGSize
            let adjustedInset: UIEdgeInsets
            let rowCount: Int
        }

        var parent: CatalogChapterTableView
        weak var controller: CatalogScrollController?
        weak var tableView: UITableView?

        private var dynamicTypeSize: DynamicTypeSize = .large
        private var titleCache: [Int: String] = [:]
        private var lastGenerationKey: AnyHashable?
        private var lastConversionMode: Int = 0
        private var lastTrigger: TriggerState?
        private var edgeScrollLink: CADisplayLink?
        private var edgeScrollStart: CFTimeInterval = 0
        private var edgeScrollStartY: CGFloat = 0
        private var edgeScrollToBottom = false
        private var pendingAutoCenter = false
        private var userInteractedSinceTrigger = false
        private var settledKey: SettledKey?
        private var edgeTarget = CatalogEdgeTarget()
        private var reportedEdgeTarget: Bool?
        private var deferredCenter: DispatchWorkItem?
        private var appliedTopOverlayInset: CGFloat = 0
        private var quickBarTracker = CatalogQuickBarScrollTracker()
        private var reportedQuickBarCollapsed: Bool?
        private var reportedCanScroll: Bool?
        private var isProgrammaticScrollActive = false
        private var programmaticScrollResetWorkItem: DispatchWorkItem?
        private var pendingManualLocateAnimated: Bool?
        private var isRefreshingInFlight = false
        private var wasLoading = false
        private var refreshEndFallback: DispatchWorkItem?
        private var lastTrackedBoundsSize: CGSize = .zero
        #if DEBUG
        private var reportedCurrentRowFrame: CGRect?
        private var pendingFrameReport = false
        #endif

        init(parent: CatalogChapterTableView) {
            self.parent = parent
        }

        var isAtBottom: Bool {
            guard let tableView else { return false }
            let maxOffset = max(
                -tableView.adjustedContentInset.top,
                tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height
            )
            guard maxOffset > -tableView.adjustedContentInset.top + 1 else { return false }
            return tableView.contentOffset.y >= maxOffset - 24
        }

        func configureRefreshControl(on tableView: UITableView, hasRefresh: Bool) {
            if hasRefresh {
                if tableView.refreshControl == nil {
                    let control = UIRefreshControl()
                    control.addTarget(self, action: #selector(handleRefresh(_:)), for: .valueChanged)
                    tableView.refreshControl = control
                } else if !parent.isLoading, !isRefreshingInFlight, tableView.refreshControl?.isRefreshing == true {
                    tableView.refreshControl?.endRefreshing()
                }
            } else if tableView.refreshControl != nil {
                refreshEndFallback?.cancel()
                refreshEndFallback = nil
                isRefreshingInFlight = false
                tableView.refreshControl = nil
            }
        }

        @objc private func handleRefresh(_ sender: UIRefreshControl) {
            guard !isRefreshingInFlight, !parent.isLoading else { return }
            isRefreshingInFlight = true
            resetQuickBarScrollTracking(forceExpand: true)
            parent.onRefresh?()
            refreshEndFallback?.cancel()
            let fallback = DispatchWorkItem { [weak self, weak sender] in
                guard let self, let sender else { return }
                if !self.parent.isLoading {
                    self.isRefreshingInFlight = false
                    if sender.isRefreshing {
                        sender.endRefreshing()
                    }
                    self.updateQuickBarTracking(isUserScrolling: false)
                }
            }
            refreshEndFallback = fallback
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: fallback)
        }

        static func shouldPreserveVisibleAnchorOnReverse(
            previous: TriggerState?,
            next: TriggerState,
            isInitial: Bool
        ) -> Bool {
            guard !isInitial, let previous else { return false }
            return previous.generationKey == next.generationKey
                && previous.isSearchActive == next.isSearchActive
                && previous.isVisible == next.isVisible
                && previous.resolvedCurrentChapterID == next.resolvedCurrentChapterID
                && previous.isReversed != next.isReversed
        }

        func sync(from next: CatalogChapterTableView, dynamicTypeSize: DynamicTypeSize, isInitial: Bool) {
            let previousRows = self.parent.rows
            let previousInteractiveDismissing = self.parent.isInteractiveDismissing
            self.parent = next
            let fontChanged = self.dynamicTypeSize != dynamicTypeSize
            self.dynamicTypeSize = dynamicTypeSize

            if wasLoading && !next.isLoading {
                isRefreshingInFlight = false
                refreshEndFallback?.cancel()
                refreshEndFallback = nil
                if tableView?.refreshControl?.isRefreshing == true {
                    tableView?.refreshControl?.endRefreshing()
                }
            }
            wasLoading = next.isLoading

            let generationChanged = lastGenerationKey != next.generationKey || lastConversionMode != next.conversionMode
            if generationChanged {
                titleCache.removeAll(keepingCapacity: true)
                lastGenerationKey = next.generationKey
                lastConversionMode = next.conversionMode
            }

            let trigger = TriggerState(
                generationKey: next.generationKey,
                isReversed: next.isReversed,
                resolvedCurrentChapterID: next.resolvedCurrentChapterID,
                isSearchActive: next.isSearchActive,
                isVisible: next.isVisible
            )

            let onlyReverseChanged = Self.shouldPreserveVisibleAnchorOnReverse(
                previous: lastTrigger,
                next: trigger,
                isInitial: isInitial
            )

            let reverseAnchor: (id: String, offsetFromTop: CGFloat)? = {
                guard onlyReverseChanged, let tableView else { return nil }
                return captureVisibleCenterAnchor(in: tableView, rows: previousRows)
            }()

            let triggerChanged = lastTrigger != trigger
            if isInitial || triggerChanged {
                stopEdgeScroll()
                edgeTarget = CatalogEdgeTarget()
                lastTrigger = trigger
                if onlyReverseChanged {
                    deferredCenter?.cancel()
                    deferredCenter = nil
                    pendingAutoCenter = false
                } else if next.isVisible, !next.isSearchActive, next.resolvedCurrentChapterID != nil {
                    pendingAutoCenter = true
                    userInteractedSinceTrigger = false
                    settledKey = nil
                } else {
                    deferredCenter?.cancel()
                    deferredCenter = nil
                    pendingAutoCenter = false
                }
            }

            if let tableView {
                let targetEstimated: CGFloat = next.usesPaperRows ? 50 : (next.isInk ? 56.5 : 46)
                if tableView.estimatedRowHeight != targetEstimated {
                    tableView.estimatedRowHeight = targetEstimated
                }
                quickBarTracker.rowActivationOffset = targetEstimated

                if appliedTopOverlayInset != next.topOverlayInset {
                    let wasAtTop = tableView.contentOffset.y <= -tableView.adjustedContentInset.top + 1
                    appliedTopOverlayInset = next.topOverlayInset
                    var inset = tableView.contentInset
                    inset.top = next.topOverlayInset
                    tableView.contentInset = inset
                    var indicatorInset = tableView.verticalScrollIndicatorInsets
                    indicatorInset.top = next.topOverlayInset
                    tableView.verticalScrollIndicatorInsets = indicatorInset
                    if isInitial || wasAtTop {
                        tableView.contentOffset = CGPoint(x: tableView.contentOffset.x, y: -tableView.adjustedContentInset.top)
                    }
                }

                if isInitial || generationChanged || triggerChanged || fontChanged {
                    tableView.reloadData()
                    if let reverseAnchor {
                        restoreVisibleAnchor(reverseAnchor, in: tableView)
                    }
                } else {
                    reloadVisibleCells(in: tableView)
                }

                if let locateAnimated = pendingManualLocateAnimated,
                   next.isVisible,
                   !next.isSearchActive,
                   let targetID = next.resolvedCurrentChapterID,
                   next.rows.contains(where: { $0.id == targetID }) {
                    pendingManualLocateAnimated = nil
                    pendingAutoCenter = false
                    deferredCenter?.cancel()
                    deferredCenter = nil
                    _ = scrollToCurrentChapter(animated: locateAnimated)
                } else if previousInteractiveDismissing != next.isInteractiveDismissing {
                    updateQuickBarTracking(isUserScrolling: false)
                }

                handleTableLayoutPass()
            }
        }

        func handleTableLayoutPass() {
            guard let tableView else { return }
            let boundsSize = tableView.bounds.size
            if lastTrackedBoundsSize != boundsSize {
                lastTrackedBoundsSize = boundsSize
                resetQuickBarScrollTracking(forceExpand: false)
            }
            performPendingAutoCenterIfNeeded(in: tableView)
            updateEdgeTarget()
            updateQuickBarTracking(isUserScrolling: false)
            scheduleCurrentRowFrameReportIfNeeded()
        }

        private func captureVisibleCenterAnchor(
            in tableView: UITableView,
            rows: [ChapterCatalogSnapshot.Row]
        ) -> (id: String, offsetFromTop: CGFloat)? {
            guard let visible = tableView.indexPathsForVisibleRows, !visible.isEmpty else { return nil }
            let visibleTop = tableView.contentOffset.y + tableView.adjustedContentInset.top
            let visibleHeight = max(1, tableView.bounds.height - tableView.adjustedContentInset.top - tableView.adjustedContentInset.bottom)
            let visibleCenter = visibleTop + visibleHeight * 0.5
            var bestPath: IndexPath?
            var bestDistance = CGFloat.greatestFiniteMagnitude
            var bestOffsetFromTop: CGFloat = 0
            for path in visible where rows.indices.contains(path.row) {
                let rect = tableView.rectForRow(at: path)
                let distance = abs(rect.midY - visibleCenter)
                if distance < bestDistance {
                    bestDistance = distance
                    bestPath = path
                    bestOffsetFromTop = rect.minY - visibleTop
                }
            }
            guard let bestPath else { return nil }
            return (rows[bestPath.row].id, bestOffsetFromTop)
        }

        private func restoreVisibleAnchor(
            _ anchor: (id: String, offsetFromTop: CGFloat),
            in tableView: UITableView
        ) {
            guard let targetRow = parent.rows.firstIndex(where: { $0.id == anchor.id }) else { return }
            let indexPath = IndexPath(row: targetRow, section: 0)
            beginProgrammaticScrollSuppression(autoClearAfter: 0.15)
            tableView.setContentOffset(tableView.contentOffset, animated: false)
            tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
            tableView.layoutIfNeeded()
            let rowRect = tableView.rectForRow(at: indexPath)
            let top = -tableView.adjustedContentInset.top
            let bottom = max(top, tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height)
            let desiredY = rowRect.minY - tableView.adjustedContentInset.top - anchor.offsetFromTop
            let clampedY = min(max(desiredY, top), bottom)
            tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: clampedY), animated: false)
            resetQuickBarScrollTracking(forceExpand: false)
        }

        private func reloadVisibleCells(in tableView: UITableView) {
            guard let indexPaths = tableView.indexPathsForVisibleRows, !indexPaths.isEmpty else { return }
            for indexPath in indexPaths {
                guard let cell = tableView.cellForRow(at: indexPath),
                      parent.rows.indices.contains(indexPath.row) else { continue }
                configure(cell: cell, at: indexPath)
            }
        }

        private func displayTitle(for row: ChapterCatalogSnapshot.Row, chapter: ChapterItem) -> String {
            if let cached = titleCache[row.offset] { return cached }
            let raw = parent.snapshot == nil
                ? ChapterCatalogSnapshot.displayTitle(chapter.title)
                : row.displayTitle
            let converted = ChineseConverter.convert(raw, mode: parent.conversionMode)
            titleCache[row.offset] = converted
            return converted
        }

        private func performPendingAutoCenterIfNeeded(in tableView: UITableView) {
            guard pendingAutoCenter,
                  !userInteractedSinceTrigger,
                  parent.isVisible,
                  !parent.isSearchActive,
                  let targetID = parent.resolvedCurrentChapterID,
                  tableView.window != nil,
                  tableView.bounds.width > 1,
                  tableView.bounds.height > 1 else {
                return
            }

            let key = SettledKey(
                trigger: TriggerState(
                    generationKey: parent.generationKey,
                    isReversed: parent.isReversed,
                    resolvedCurrentChapterID: parent.resolvedCurrentChapterID,
                    isSearchActive: parent.isSearchActive,
                    isVisible: parent.isVisible
                ),
                boundsSize: tableView.bounds.size,
                adjustedInset: tableView.adjustedContentInset,
                rowCount: parent.rows.count
            )
            guard settledKey != key,
                  let displayRow = parent.rows.firstIndex(where: { $0.id == targetID }) else { return }
            // Scrolling and layout can synchronously call handleTableLayoutPass again.
            settledKey = key
            deferredCenter?.cancel()

            let perfStart = ProcessInfo.processInfo.systemUptime
            let indexPath = IndexPath(row: displayRow, section: 0)
            // Cancel any inertial motion before two-pass center scroll so variable-height cells resolve cleanly.
            tableView.setContentOffset(tableView.contentOffset, animated: false)
            tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
            tableView.layoutIfNeeded()
            tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
            PerfTrace.mark("catalog.jump", "ms=\(PerfTrace.elapsedMs(since: perfStart)) chapters=\(parent.chapters.count)")
            scheduleCurrentRowFrameReportIfNeeded()

            guard settledKey == key else { return }
            let verify = DispatchWorkItem { [weak self, weak tableView] in
                guard let self, let tableView, self.settledKey == key,
                      self.pendingAutoCenter, !self.userInteractedSinceTrigger,
                      tableView.window != nil else { return }
                tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
                self.updateEdgeTarget()
                self.updateQuickBarTracking(isUserScrolling: false)
                self.scheduleCurrentRowFrameReportIfNeeded()
            }
            deferredCenter = verify
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: verify)
        }

        private func scheduleCurrentRowFrameReportIfNeeded() {
            #if DEBUG
            guard parent.onCurrentRowFrameChange != nil, !pendingFrameReport else { return }
            pendingFrameReport = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingFrameReport = false
                guard let onFrameChange = self.parent.onCurrentRowFrameChange else { return }
                let nextFrame = self.computeCurrentRowFrameInWindow()
                if self.reportedCurrentRowFrame != nextFrame {
                    self.reportedCurrentRowFrame = nextFrame
                    onFrameChange(nextFrame)
                }
            }
            #endif
        }

        #if DEBUG
        private func computeCurrentRowFrameInWindow() -> CGRect? {
            guard let tableView,
                  let window = tableView.window,
                  parent.isVisible,
                  let targetID = parent.resolvedCurrentChapterID,
                  let displayRow = parent.rows.firstIndex(where: { $0.id == targetID }) else {
                return nil
            }
            let indexPath = IndexPath(row: displayRow, section: 0)
            guard tableView.indexPathsForVisibleRows?.contains(indexPath) == true else {
                return nil
            }
            tableView.layoutIfNeeded()
            let rowRect = tableView.rectForRow(at: indexPath)
            guard !rowRect.isEmpty else { return nil }
            return tableView.convert(rowRect, to: window)
        }
        #endif

        func scrollToTop(animated: Bool) { scrollToEdge(bottom: false, animated: animated) }
        func scrollToBottom(animated: Bool) { scrollToEdge(bottom: true, animated: animated) }

        @discardableResult
        func scrollToCurrentChapter(animated: Bool) -> Bool {
            stopEdgeScroll()
            deferredCenter?.cancel()
            deferredCenter = nil
            pendingAutoCenter = false
            pendingManualLocateAnimated = nil
            guard let tableView,
                  let targetID = parent.resolvedCurrentChapterID,
                  let displayRow = parent.rows.firstIndex(where: { $0.id == targetID }) else {
                return false
            }
            userInteractedSinceTrigger = true
            let indexPath = IndexPath(row: displayRow, section: 0)
            // Cancel active inertial motion before centering so rapid repeated taps stay accurate.
            tableView.setContentOffset(tableView.contentOffset, animated: false)
            resetQuickBarScrollTracking(forceExpand: true)

            if !animated || UIAccessibility.isReduceMotionEnabled {
                beginProgrammaticScrollSuppression(autoClearAfter: 0.12)
                tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
                tableView.layoutIfNeeded()
                tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
                endProgrammaticScrollSuppression()
                updateEdgeTarget(isUserScrolling: false)
                updateQuickBarTracking(isUserScrolling: false)
                scheduleCurrentRowFrameReportIfNeeded()
            } else {
                beginProgrammaticScrollSuppression(autoClearAfter: 0.45)
                tableView.scrollToRow(at: indexPath, at: .middle, animated: true)
            }
            return true
        }

        func requestCenterCurrentChapterOnNextSync(animated: Bool) {
            pendingManualLocateAnimated = animated
        }

        func resetQuickBarScrollTracking(forceExpand: Bool) {
            let effectiveY: CGFloat? = tableView.map { tv in
                let top = -tv.adjustedContentInset.top
                let bottom = max(top, tv.contentSize.height + tv.adjustedContentInset.bottom - tv.bounds.height)
                return min(max(tv.contentOffset.y - top, 0), max(0, bottom - top))
            }
            if quickBarTracker.resetBaseline(effectiveY: effectiveY, forceExpand: forceExpand) {
                publishQuickBarCollapsed(quickBarTracker.isCollapsed)
            } else if forceExpand {
                publishQuickBarCollapsed(false)
            }
        }

        private func beginProgrammaticScrollSuppression(autoClearAfter delay: TimeInterval) {
            isProgrammaticScrollActive = true
            programmaticScrollResetWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.endProgrammaticScrollSuppression()
                self?.updateEdgeTarget(isUserScrolling: false)
                self?.updateQuickBarTracking(isUserScrolling: false)
            }
            programmaticScrollResetWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }

        private func endProgrammaticScrollSuppression() {
            programmaticScrollResetWorkItem?.cancel()
            programmaticScrollResetWorkItem = nil
            isProgrammaticScrollActive = false
        }

        private func scrollToEdge(bottom: Bool, animated: Bool) {
            stopEdgeScroll()
            deferredCenter?.cancel()
            deferredCenter = nil
            guard let tableView, !parent.rows.isEmpty else { return }
            userInteractedSinceTrigger = true
            pendingAutoCenter = false
            tableView.setContentOffset(tableView.contentOffset, animated: false)
            resetQuickBarScrollTracking(forceExpand: true)
            edgeScrollToBottom = bottom
            if !animated || UIAccessibility.isReduceMotionEnabled {
                finishEdgeScroll(in: tableView)
                return
            }
            isProgrammaticScrollActive = true
            edgeScrollStartY = tableView.contentOffset.y
            edgeScrollStart = CACurrentMediaTime()
            let link = CADisplayLink(target: self, selector: #selector(stepEdgeScroll))
            edgeScrollLink = link
            link.add(to: .main, forMode: .common)
            publishEdgeTarget(bottom)
        }

        @objc private func stepEdgeScroll() {
            guard let tableView, !parent.rows.isEmpty, tableView.window != nil else {
                stopEdgeScroll()
                return
            }
            let progress = CGFloat(min((CACurrentMediaTime() - edgeScrollStart) / 0.35, 1))
            if progress >= 1 {
                finishEdgeScroll(in: tableView)
                return
            }
            let top = -tableView.adjustedContentInset.top
            let bottom = max(top, tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height)
            let target = edgeScrollToBottom ? bottom : top
            let y = edgeScrollStartY + (target - edgeScrollStartY) * progress * (2 - progress)
            tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: y), animated: false)
        }

        private func finishEdgeScroll(in tableView: UITableView) {
            stopEdgeScroll()
            endProgrammaticScrollSuppression()
            let row = edgeScrollToBottom ? parent.rows.count - 1 : 0
            tableView.scrollToRow(at: IndexPath(row: row, section: 0), at: edgeScrollToBottom ? .bottom : .top, animated: false)
            tableView.layoutIfNeeded()
            let top = -tableView.adjustedContentInset.top
            let bottom = max(top, tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height)
            tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: edgeScrollToBottom ? bottom : top), animated: false)
            updateEdgeTarget()
            resetQuickBarScrollTracking(forceExpand: true)
        }

        func cancelDeferredWork() {
            stopEdgeScroll()
            deferredCenter?.cancel()
            deferredCenter = nil
            refreshEndFallback?.cancel()
            refreshEndFallback = nil
            programmaticScrollResetWorkItem?.cancel()
            programmaticScrollResetWorkItem = nil
            isProgrammaticScrollActive = false
            pendingAutoCenter = false
            pendingManualLocateAnimated = nil
        }

        func stopEdgeScroll() {
            edgeScrollLink?.invalidate()
            edgeScrollLink = nil
        }

        private func updateEdgeTarget(isUserScrolling: Bool? = nil) {
            guard let tableView, edgeScrollLink == nil else { return }
            let top = -tableView.adjustedContentInset.top
            let bottom = max(top, tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height)
            edgeTarget.update(
                offset: tableView.contentOffset.y, top: top, bottom: bottom,
                isUserScrolling: isUserScrolling ?? (tableView.isDragging || tableView.isDecelerating)
            )
            publishEdgeTarget(edgeTarget.goesToTop)
            publishCanScroll(bottom > top + 2)
        }

        private func updateQuickBarTracking(isUserScrolling: Bool? = nil) {
            guard let tableView else { return }
            let userScrolling = isUserScrolling ?? (tableView.isDragging || tableView.isDecelerating)
            let isRefreshing = isRefreshingInFlight || parent.isLoading || (tableView.refreshControl?.isRefreshing == true)
            let isPaused = parent.isInteractiveDismissing
                || isProgrammaticScrollActive
                || edgeScrollLink != nil
                || pendingAutoCenter
                || !parent.isVisible
            let forceExpand = parent.isSearchActive || isRefreshing
            let changed = quickBarTracker.update(
                contentOffsetY: tableView.contentOffset.y,
                topInset: tableView.adjustedContentInset.top,
                bottomInset: tableView.adjustedContentInset.bottom,
                contentHeight: tableView.contentSize.height,
                viewportHeight: tableView.bounds.height,
                isUserScroll: userScrolling,
                isPaused: isPaused,
                forceExpand: forceExpand
            )
            publishCanScroll(quickBarTracker.canScroll)
            if changed {
                publishQuickBarCollapsed(quickBarTracker.isCollapsed)
            }
        }

        private func publishEdgeTarget(_ goesToTop: Bool) {
            guard reportedEdgeTarget != goesToTop else { return }
            reportedEdgeTarget = goesToTop
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reportedEdgeTarget == goesToTop else { return }
                self.parent.onEdgeTargetChange(goesToTop)
            }
        }

        private func publishQuickBarCollapsed(_ collapsed: Bool) {
            guard parent.onQuickBarCollapsedChange != nil, reportedQuickBarCollapsed != collapsed else { return }
            reportedQuickBarCollapsed = collapsed
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reportedQuickBarCollapsed == collapsed else { return }
                self.parent.onQuickBarCollapsedChange?(collapsed)
            }
        }

        private func publishCanScroll(_ canScroll: Bool) {
            guard parent.onCanScrollChange != nil, reportedCanScroll != canScroll else { return }
            reportedCanScroll = canScroll
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reportedCanScroll == canScroll else { return }
                self.parent.onCanScrollChange?(canScroll)
            }
        }

        // MARK: - UITableViewDataSource

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            parent.rows.count
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let identifier: String = {
                if parent.usesPaperRows { return CatalogDengxiaChapterCell.reuseIdentifier }
                if parent.isInk { return CatalogInkChapterCell.reuseIdentifier }
                return CatalogClassicChapterCell.reuseIdentifier
            }()
            let cell = tableView.dequeueReusableCell(withIdentifier: identifier, for: indexPath)
            configure(cell: cell, at: indexPath)
            return cell
        }

        private func configure(cell: UITableViewCell, at indexPath: IndexPath) {
            guard parent.rows.indices.contains(indexPath.row) else { return }
            let row = parent.rows[indexPath.row]
            let chapter = parent.chapters[row.offset]
            let isCurrent = row.id == parent.resolvedCurrentChapterID
            let isCached = parent.cachedChapterIDs.contains(row.id)
            let isRead = parent.currentIndex.map { chapter.index < $0 } ?? false
            let title = displayTitle(for: row, chapter: chapter)
            let resolvedNumber = parent.displayNumbersByOffset.indices.contains(row.offset)
                ? parent.displayNumbersByOffset[row.offset]
                : nil

            if let dengxiaCell = cell as? CatalogDengxiaChapterCell {
                dengxiaCell.configure(
                    chapter: chapter,
                    displayNumber: resolvedNumber,
                    title: title,
                    isCurrent: isCurrent,
                    isCached: isCached,
                    dynamicTypeSize: dynamicTypeSize
                )
            } else if let inkCell = cell as? CatalogInkChapterCell {
                inkCell.configure(
                    chapter: chapter,
                    displayNumber: resolvedNumber,
                    title: title,
                    isCurrent: isCurrent,
                    isCached: isCached,
                    hasVolumes: parent.hasVolumes,
                    dynamicTypeSize: dynamicTypeSize
                )
            } else if let classicCell = cell as? CatalogClassicChapterCell {
                let tone = CatalogClassicRowTextTone.resolve(
                    isCurrent: isCurrent,
                    isVolume: chapter.isVolume,
                    isRead: isRead,
                    isCached: isCached,
                    hasProgress: parent.currentIndex != nil
                )
                let textColor: UIColor = {
                    switch tone {
                    case .current: return UIColor(parent.accentColor)
                    case .primary: return AppSkinPalette.active.ui(.labelText)
                    case .cached: return UIColor(parent.accentColor.opacity(0.55))
                    case .unread: return AppSkinPalette.active.ui(.secondaryLabelText).withAlphaComponent(0.8)
                    }
                }()
                let numberText: String = {
                    if chapter.isVolume { return "卷" }
                    let number = resolvedNumber ?? (chapter.index + 1)
                    return "\(number)."
                }()
                classicCell.tintColor = UIColor(parent.accentColor)
                classicCell.configure(
                    chapter: chapter,
                    numberText: numberText,
                    title: title,
                    isCurrent: isCurrent,
                    isCached: isCached,
                    textColor: textColor,
                    dynamicTypeSize: dynamicTypeSize
                )
            }
            let metadata = [chapter.updateTime, isCached ? String(localized: "已缓存") : nil].compactMap { $0 }
            cell.accessibilityValue = chapter.isVolume || metadata.isEmpty ? nil : metadata.joined(separator: "，")
        }

        // MARK: - UITableViewDelegate

        var isInteractionBlocked: Bool {
            parent.isInteractiveDismissing || parent.transitionGuard?.isExitingTransition == true
        }

        private func selectableRow(at indexPath: IndexPath, in tableView: UITableView) -> Bool {
            guard tableView.window != nil, !isInteractionBlocked,
                  parent.rows.indices.contains(indexPath.row) else { return false }
            let row = parent.rows[indexPath.row]
            return !parent.chapters[row.offset].isVolume
        }

        func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
            if parent.isInk || parent.usesPaperRows {
                return UITableView.automaticDimension
            }
            return 46
        }

        func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
            selectableRow(at: indexPath, in: tableView)
        }

        func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
            selectableRow(at: indexPath, in: tableView) ? indexPath : nil
        }

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: true)
            guard selectableRow(at: indexPath, in: tableView) else { return }
            let row = parent.rows[indexPath.row]
            let chapter = parent.chapters[row.offset]
            userInteractedSinceTrigger = true
            pendingAutoCenter = false
            deferredCenter?.cancel()
            deferredCenter = nil
            parent.onSelectChapter(chapter)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            stopEdgeScroll()
            endProgrammaticScrollSuppression()
            userInteractedSinceTrigger = true
            pendingAutoCenter = false
            deferredCenter?.cancel()
            deferredCenter = nil
            updateEdgeTarget(isUserScrolling: false)
            updateQuickBarTracking(isUserScrolling: false)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            updateEdgeTarget()
            updateQuickBarTracking()
            scheduleCurrentRowFrameReportIfNeeded()
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            endProgrammaticScrollSuppression()
            updateEdgeTarget(isUserScrolling: false)
            updateQuickBarTracking(isUserScrolling: false)
            scheduleCurrentRowFrameReportIfNeeded()
        }
    }
}

/// Wrapper view notifying the coordinator when UIKit finishes sizing or moving the table into a window,
/// including after SwiftUI slide transitions settle.
final class CatalogTableContainerView: UIView {
    let tableView = UITableView(frame: .zero, style: .plain)
    var onLayout: (() -> Void)?
    var shouldBlockInteraction: (() -> Bool)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topAnchor),
            tableView.leadingAnchor.constraint(equalTo: leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if shouldBlockInteraction?() == true { return nil }
        return super.hitTest(point, with: event)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            onLayout?()
        }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        onLayout?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, bounds.width > 1, bounds.height > 1 else { return }
        tableView.layoutIfNeeded()
        onLayout?()
    }
}

private func makeReadableWidthContainer(in contentView: UIView) -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(container)

    let preferredWidth = container.widthAnchor.constraint(equalToConstant: AppWideLayout.readableWidth)
    preferredWidth.priority = .defaultHigh

    NSLayoutConstraint.activate([
        container.topAnchor.constraint(equalTo: contentView.topAnchor),
        container.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        container.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
        container.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor),
        container.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor),
        preferredWidth
    ])
    return container
}

/// The text stays legible beside a long title and is announced once via the cell's accessibility value.
private func makeCatalogCacheLabel() -> UILabel {
    let label = UILabel()
    label.text = String(localized: "已缓存")
    label.font = UIFont.preferredFont(forTextStyle: .caption1)
    label.adjustsFontForContentSizeCategory = true
    label.isAccessibilityElement = false
    label.setContentHuggingPriority(.required, for: .horizontal)
    label.setContentCompressionResistancePriority(.required, for: .horizontal)
    return label
}

private final class CatalogChapterUpdateTimeLabel: UILabel {
    init() {
        super.init(frame: .zero)
        font = .preferredFont(forTextStyle: .caption2)
        adjustsFontForContentSizeCategory = true
        numberOfLines = 1
        lineBreakMode = .byTruncatingTail
        textAlignment = .right
        isAccessibilityElement = false
        setContentHuggingPriority(.required, for: .horizontal)
        // Bound long source strings so the title and other row indicators
        // still have room at narrow widths.
        let maximumWidth = widthAnchor.constraint(lessThanOrEqualToConstant: 112)
        maximumWidth.priority = .defaultHigh
        maximumWidth.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ chapter: ChapterItem, color: UIColor) {
        text = chapter.isVolume ? nil : chapter.updateTime
        isHidden = text?.isEmpty != false
        textColor = color
    }
}

final class CatalogClassicChapterCell: UITableViewCell {
    static let reuseIdentifier = "CatalogClassicChapterCell"

    private let cacheLabel = makeCatalogCacheLabel()
    private let updateTimeLabel = CatalogChapterUpdateTimeLabel()
    private let numberLabel = UILabel()
    private let titleLabel = UILabel()
    private let dividerView = UIView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let canvas = AppSkinPalette.active.ui(.pageCanvas)
        backgroundColor = canvas
        contentView.backgroundColor = canvas

        let container = makeReadableWidthContainer(in: contentView)

        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        numberLabel.setContentHuggingPriority(.required, for: .horizontal)
        numberLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail

        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.backgroundColor = .separator

        let stack = UIStackView(arrangedSubviews: [numberLabel, titleLabel, updateTimeLabel, cacheLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = AppSpacing.xSmall

        container.addSubview(stack)
        container.addSubview(dividerView)

        let dividerHeight = 1.0 / max(1.0, UIScreen.main.scale)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: AppSpacing.standard),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -AppSpacing.standard),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: dividerView.topAnchor),
            dividerView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: AppSpacing.standard),
            dividerView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            dividerView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            dividerView.heightAnchor.constraint(equalToConstant: dividerHeight)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        chapter: ChapterItem,
        numberText: String,
        title: String,
        isCurrent: Bool,
        isCached: Bool,
        textColor: UIColor,
        dynamicTypeSize: DynamicTypeSize
    ) {
        let canvas = AppSkinPalette.active.ui(.pageCanvas)
        backgroundColor = canvas
        contentView.backgroundColor = canvas

        let fontSize = AppScaledFont.scaledSize(15, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .regular)
        numberLabel.font = chapter.isVolume ? font : UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
        numberLabel.textColor = textColor
        numberLabel.text = numberText
        numberLabel.isAccessibilityElement = false

        titleLabel.font = font
        titleLabel.textColor = textColor
        titleLabel.text = title
        titleLabel.isAccessibilityElement = false
        cacheLabel.isHidden = chapter.isVolume || !isCached
        cacheLabel.textColor = tintColor
        updateTimeLabel.configure(chapter, color: .secondaryLabel)

        selectionStyle = chapter.isVolume ? .none : .default
        isAccessibilityElement = true
        accessibilityElementsHidden = false
        if chapter.isVolume {
            accessibilityIdentifier = nil
            accessibilityTraits = .header
            accessibilityLabel = "\(numberText) \(title)"
        } else {
            accessibilityIdentifier = "chapter.row.\(chapter.index)"
            accessibilityTraits = isCurrent ? [.button, .selected] : [.button]
            accessibilityLabel = "\(numberText) \(title)"
        }
    }
}

final class CatalogInkChapterCell: UITableViewCell {
    static let reuseIdentifier = "CatalogInkChapterCell"

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let cacheLabel = makeCatalogCacheLabel()
    private let updateTimeLabel = CatalogChapterUpdateTimeLabel()
    private let indexLabel = UILabel()
    private let hairlineView = UIView()
    private let trailingGroup: UIStackView
    private let rowStack: UIStackView
    private var rowLeadingConstraint: NSLayoutConstraint?
    private var hairlineLeadingConstraint: NSLayoutConstraint?
    private var leadingIndexMinWidth: NSLayoutConstraint?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        let stack = UIStackView()
        let trailing = UIStackView()
        self.rowStack = stack
        self.trailingGroup = trailing
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let canvas = InkPaper.uiCanvas
        backgroundColor = canvas
        contentView.backgroundColor = canvas

        let container = makeReadableWidthContainer(in: contentView)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.isAccessibilityElement = false
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textAlignment = .left
        titleLabel.isAccessibilityElement = false

        indexLabel.translatesAutoresizingMaskIntoConstraints = false
        indexLabel.textAlignment = .left
        indexLabel.isAccessibilityElement = false
        indexLabel.setContentHuggingPriority(.required, for: .horizontal)
        indexLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        leadingIndexMinWidth = indexLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 26)
        leadingIndexMinWidth?.priority = .defaultHigh

        hairlineView.translatesAutoresizingMaskIntoConstraints = false
        hairlineView.backgroundColor = InkPaper.uiHairline

        trailingGroup.addArrangedSubview(updateTimeLabel)
        trailingGroup.addArrangedSubview(cacheLabel)
        trailingGroup.translatesAutoresizingMaskIntoConstraints = false
        trailingGroup.axis = .horizontal
        trailingGroup.alignment = .center
        trailingGroup.spacing = 8
        trailingGroup.setContentHuggingPriority(.required, for: .horizontal)
        trailingGroup.setContentCompressionResistancePriority(.required, for: .horizontal)

        rowStack.addArrangedSubview(iconView)
        rowStack.addArrangedSubview(indexLabel)
        rowStack.addArrangedSubview(titleLabel)
        rowStack.addArrangedSubview(trailingGroup)
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        rowStack.axis = .horizontal
        rowStack.alignment = .center
        rowStack.spacing = 8

        container.addSubview(rowStack)
        container.addSubview(hairlineView)

        let minHeight = container.heightAnchor.constraint(greaterThanOrEqualToConstant: 56.5)
        minHeight.priority = .defaultHigh

        let leading = rowStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 22)
        let lineLeading = hairlineView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 22)
        rowLeadingConstraint = leading
        hairlineLeadingConstraint = lineLeading

        NSLayoutConstraint.activate([
            leading,
            rowStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -22),
            rowStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            rowStack.bottomAnchor.constraint(equalTo: hairlineView.topAnchor, constant: -6),
            minHeight,
            lineLeading,
            hairlineView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -22),
            hairlineView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            hairlineView.heightAnchor.constraint(equalToConstant: 0.5)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        chapter: ChapterItem,
        displayNumber: Int?,
        title: String,
        isCurrent: Bool,
        isCached: Bool,
        hasVolumes: Bool,
        dynamicTypeSize: DynamicTypeSize
    ) {
        let canvas = InkPaper.uiCanvas
        backgroundColor = canvas
        contentView.backgroundColor = canvas
        hairlineView.backgroundColor = InkPaper.uiHairline

        updateTimeLabel.configure(chapter, color: InkPaper.uiInkSecondary)
        let indent: CGFloat = chapter.isVolume ? 0 : (hasVolumes ? 16 : 0)
        rowStack.spacing = chapter.isVolume ? 6 : 8
        rowLeadingConstraint?.constant = 22 + indent
        hairlineLeadingConstraint?.constant = 22 + indent

        let titleSize = AppScaledFont.scaledSize(16, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
        let indexSize = AppScaledFont.scaledSize(13, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
        let indexFont = UIFont.monospacedDigitSystemFont(ofSize: indexSize, weight: .regular)
        indexLabel.font = indexFont

        if chapter.isVolume {
            let chevronSize = AppScaledFont.scaledSize(11, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
            iconView.isHidden = false
            iconView.image = UIImage(
                systemName: "chevron.down",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: chevronSize, weight: .bold)
            )
            iconView.tintColor = InkPaper.uiInkTertiary

            titleLabel.font = UIFont.systemFont(ofSize: titleSize, weight: .semibold)
            titleLabel.textColor = InkPaper.uiInk
            titleLabel.text = title

            cacheLabel.isHidden = true
            indexLabel.isHidden = true
            indexLabel.text = nil
            leadingIndexMinWidth?.isActive = false
            trailingGroup.isHidden = updateTimeLabel.isHidden && cacheLabel.isHidden
            selectionStyle = .none

            isAccessibilityElement = true
            accessibilityElementsHidden = false
            accessibilityIdentifier = nil
            accessibilityTraits = .header
            accessibilityLabel = title
        } else {
            let resolvedNumber = displayNumber ?? (chapter.index + 1)
            let bookSize = AppScaledFont.scaledSize(15, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
            iconView.isHidden = !isCurrent
            if isCurrent {
                iconView.image = UIImage(
                    systemName: "book",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: bookSize, weight: .semibold)
                )
                iconView.tintColor = InkPaper.uiAccent
            } else {
                iconView.image = nil
            }

            titleLabel.font = UIFont.systemFont(ofSize: titleSize, weight: isCurrent ? .semibold : .regular)
            titleLabel.textColor = isCurrent ? InkPaper.uiAccent : InkPaper.uiInk
            titleLabel.text = title

            cacheLabel.isHidden = !isCached
            cacheLabel.textColor = InkPaper.uiAccent

            indexLabel.isHidden = false
            indexLabel.text = "\(resolvedNumber)"
            indexLabel.textColor = isCurrent ? InkPaper.uiAccent : InkPaper.uiInkTertiary
            leadingIndexMinWidth?.isActive = true
            trailingGroup.isHidden = updateTimeLabel.isHidden && cacheLabel.isHidden
            selectionStyle = .default

            isAccessibilityElement = true
            accessibilityElementsHidden = false
            accessibilityIdentifier = "chapter.row.\(chapter.index)"
            accessibilityTraits = isCurrent ? [.button, .selected] : [.button]
            accessibilityLabel = "\(resolvedNumber), \(title)"
        }
    }
}

final class CatalogDengxiaChapterCell: UITableViewCell {
    static let reuseIdentifier = "CatalogDengxiaChapterCell"

    private let volumeContainer = UIView()
    private let volumeLabel = UILabel()
    private let chapterContainer = UIView()
    private let accentStripe = UIView()
    private let indexLabel = UILabel()
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let cacheLabel = makeCatalogCacheLabel()
    private let updateTimeLabel = CatalogChapterUpdateTimeLabel()
    private let hairlineView = UIView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let canvas = InkPaper.uiCanvas
        backgroundColor = canvas
        contentView.backgroundColor = canvas

        let container = makeReadableWidthContainer(in: contentView)

        volumeContainer.translatesAutoresizingMaskIntoConstraints = false
        volumeLabel.translatesAutoresizingMaskIntoConstraints = false
        volumeLabel.numberOfLines = 1
        volumeLabel.lineBreakMode = .byTruncatingTail
        volumeContainer.addSubview(volumeLabel)
        NSLayoutConstraint.activate([
            volumeLabel.topAnchor.constraint(equalTo: volumeContainer.topAnchor, constant: 22),
            volumeLabel.bottomAnchor.constraint(equalTo: volumeContainer.bottomAnchor, constant: -8),
            volumeLabel.leadingAnchor.constraint(equalTo: volumeContainer.leadingAnchor, constant: Dengxia.gutter),
            volumeLabel.trailingAnchor.constraint(equalTo: volumeContainer.trailingAnchor, constant: -Dengxia.gutter)
        ])

        chapterContainer.translatesAutoresizingMaskIntoConstraints = false

        accentStripe.translatesAutoresizingMaskIntoConstraints = false
        accentStripe.backgroundColor = InkPaper.uiAccent

        indexLabel.translatesAutoresizingMaskIntoConstraints = false
        indexLabel.textAlignment = .left
        indexLabel.isAccessibilityElement = false
        indexLabel.setContentHuggingPriority(.required, for: .horizontal)
        indexLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textAlignment = .left
        titleLabel.isAccessibilityElement = false

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.text = "在读"
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let trailingGroup = UIStackView(arrangedSubviews: [updateTimeLabel, statusLabel, cacheLabel])
        trailingGroup.spacing = 8
        trailingGroup.translatesAutoresizingMaskIntoConstraints = false
        trailingGroup.axis = .horizontal
        trailingGroup.alignment = .center
        trailingGroup.setContentHuggingPriority(.required, for: .horizontal)
        trailingGroup.setContentCompressionResistancePriority(.required, for: .horizontal)

        hairlineView.translatesAutoresizingMaskIntoConstraints = false
        hairlineView.backgroundColor = InkPaper.uiHairline

        let minChapterHeight = chapterContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 50)
        minChapterHeight.priority = .defaultHigh

        chapterContainer.addSubview(accentStripe)
        chapterContainer.addSubview(indexLabel)
        chapterContainer.addSubview(titleLabel)
        chapterContainer.addSubview(trailingGroup)
        chapterContainer.addSubview(hairlineView)

        NSLayoutConstraint.activate([
            accentStripe.leadingAnchor.constraint(equalTo: chapterContainer.leadingAnchor),
            accentStripe.topAnchor.constraint(equalTo: chapterContainer.topAnchor, constant: 12),
            accentStripe.bottomAnchor.constraint(equalTo: chapterContainer.bottomAnchor, constant: -12),
            accentStripe.widthAnchor.constraint(equalToConstant: 2),

            indexLabel.leadingAnchor.constraint(equalTo: chapterContainer.leadingAnchor, constant: Dengxia.gutter),
            indexLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
            indexLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: indexLabel.trailingAnchor, constant: 8),
            titleLabel.topAnchor.constraint(equalTo: chapterContainer.topAnchor, constant: 12),
            titleLabel.bottomAnchor.constraint(equalTo: hairlineView.topAnchor, constant: -12),

            trailingGroup.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 10),
            trailingGroup.trailingAnchor.constraint(equalTo: chapterContainer.trailingAnchor, constant: -Dengxia.gutter),
            trailingGroup.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            hairlineView.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            hairlineView.trailingAnchor.constraint(equalTo: chapterContainer.trailingAnchor, constant: -Dengxia.gutter),
            hairlineView.bottomAnchor.constraint(equalTo: chapterContainer.bottomAnchor),
            hairlineView.heightAnchor.constraint(equalToConstant: 0.5),
            minChapterHeight
        ])

        let rootStack = UIStackView(arrangedSubviews: [volumeContainer, chapterContainer])
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.axis = .vertical
        container.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: container.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            rootStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        chapter: ChapterItem,
        displayNumber: Int?,
        title: String,
        isCurrent: Bool,
        isCached: Bool,
        dynamicTypeSize: DynamicTypeSize
    ) {
        let canvas = InkPaper.uiCanvas
        backgroundColor = canvas
        contentView.backgroundColor = canvas
        hairlineView.backgroundColor = InkPaper.uiHairline

        updateTimeLabel.configure(chapter, color: InkPaper.uiInkSecondary)
        if chapter.isVolume {
            volumeContainer.isHidden = false
            chapterContainer.isHidden = true

            let volumeSize = AppScaledFont.scaledSize(12, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: volumeSize, weight: .medium),
                .foregroundColor: InkPaper.uiInkSecondary,
                .kern: 1.2
            ]
            volumeLabel.attributedText = NSAttributedString(string: title, attributes: attrs)
            selectionStyle = .none

            isAccessibilityElement = true
            accessibilityElementsHidden = false
            accessibilityIdentifier = nil
            accessibilityTraits = .header
            accessibilityLabel = title
        } else {
            let resolvedNumber = displayNumber ?? (chapter.index + 1)
            volumeContainer.isHidden = true
            chapterContainer.isHidden = false

            let indexSize = AppScaledFont.scaledSize(12, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
            indexLabel.font = UIFont.monospacedDigitSystemFont(ofSize: indexSize, weight: .regular)
            indexLabel.textColor = isCurrent ? InkPaper.uiAccent : InkPaper.uiInkTertiary
            indexLabel.text = "\(resolvedNumber)"

            let titleSize = AppScaledFont.scaledSize(16, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
            titleLabel.font = UIFont.systemFont(ofSize: titleSize, weight: isCurrent ? .semibold : .regular)
            titleLabel.textColor = isCurrent ? InkPaper.uiAccent : InkPaper.uiInk
            titleLabel.text = title

            accentStripe.isHidden = !isCurrent
            accentStripe.backgroundColor = InkPaper.uiAccent

            statusLabel.isHidden = !isCurrent
            let statusSize = AppScaledFont.scaledSize(12, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
            statusLabel.font = UIFont.systemFont(ofSize: statusSize, weight: .regular)
            statusLabel.textColor = InkPaper.uiAccent

            cacheLabel.isHidden = !isCached
            cacheLabel.textColor = InkPaper.uiAccent

            selectionStyle = .default
            isAccessibilityElement = true
            accessibilityElementsHidden = false
            accessibilityIdentifier = "chapter.row.\(chapter.index)"
            accessibilityTraits = isCurrent ? [.button, .selected] : [.button]
            accessibilityLabel = isCurrent ? "\(resolvedNumber), \(title), 在读" : "\(resolvedNumber), \(title)"
        }
    }
}
