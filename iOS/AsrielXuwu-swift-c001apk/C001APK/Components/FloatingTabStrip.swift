import Observation
import SwiftUI
import UIKit

/// Unified horizontal capsule segment strip matching HomeView typography, pill sizing, and Liquid Glass chrome.
public struct FloatingTabStrip<Item: Identifiable & Hashable>: View where Item.ID: Hashable {
    public let items: [Item]
    public let selection: Item?
    public let titleProvider: (Item) -> String
    public var badgeProvider: ((Item) -> Int)?
    public var badgeRevision: Int
    public var onSelect: (Item) -> Void
    public var onReselect: ((Item) -> Void)?

    public init(
        items: [Item],
        selection: Item?,
        titleProvider: @escaping (Item) -> String,
        badgeProvider: ((Item) -> Int)? = nil,
        badgeRevision: Int = 0,
        onSelect: @escaping (Item) -> Void,
        onReselect: ((Item) -> Void)? = nil
    ) {
        self.items = items
        self.selection = selection
        self.titleProvider = titleProvider
        self.badgeProvider = badgeProvider
        self.badgeRevision = badgeRevision
        self.onSelect = onSelect
        self.onReselect = onReselect
    }

    public var body: some View {
        let _ = badgeRevision
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(items) { item in
                            let isSelected = (selection?.id == item.id)
                            let unreadCount = badgeProvider?(item) ?? 0
                            Button {
                                if isSelected {
                                    onReselect?(item)
                                } else {
                                    withAnimation(.snappy(duration: 0.24)) {
                                        onSelect(item)
                                    }
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Text(titleProvider(item))
                                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                        .lineLimit(1)
                                    if unreadCount > 0 {
                                        Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                                            .font(.caption2.weight(.bold))
                                            .monospacedDigit()
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.red, in: Capsule())
                                            .foregroundStyle(.white)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .contentShape(Capsule())
                                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                .glassEffect(.regular.interactive(), in: .capsule)
                            }
                            .buttonStyle(.plain)
                            .contentShape(Capsule())
                            .id(item.id)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .scrollClipDisabled()
            .onChange(of: selection?.id) { _, newID in
                guard let newID else { return }
                withAnimation(.snappy(duration: 0.24)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }
}

/// Bottom-trailing UIKit 120Hz vertical Pomodoro tick-wheel category switcher.
/// Renders bare floating typography and ruler ticks with crisp opacity attenuation,
/// supporting tap switching, center tap scroll-to-top, inertial flick scrolling,
/// full-list long-press focus scrubbing, and seamless right-edge indicator morphing.
public struct FloatingCategoryWheel<Item: Identifiable & Hashable>: UIViewRepresentable where Item.ID: Hashable {
    public let items: [Item]
    public let selection: Item?
    public let titleProvider: (Item) -> String
    public let isEdgeMinimized: Bool
    public let maxExpandedHeight: CGFloat
    public let availableFocusAbove: CGFloat?
    public let availableFocusBelow: CGFloat?
    public let verticalRatio: Double
    public var onSelect: (Item) -> Void
    public var onReselect: ((Item) -> Void)?
    public var onFocusChanged: ((Bool) -> Void)?
    public var onExpandFromEdge: (() -> Void)?
    public var onMinimizeToEdge: (() -> Void)?

    public init(
        items: [Item],
        selection: Item?,
        titleProvider: @escaping (Item) -> String,
        isEdgeMinimized: Bool = false,
        maxExpandedHeight: CGFloat = 520,
        availableFocusAbove: CGFloat? = nil,
        availableFocusBelow: CGFloat? = nil,
        verticalRatio: Double = 0.0,
        onSelect: @escaping (Item) -> Void,
        onReselect: ((Item) -> Void)? = nil,
        onFocusChanged: ((Bool) -> Void)? = nil,
        onExpandFromEdge: (() -> Void)? = nil,
        onMinimizeToEdge: (() -> Void)? = nil
    ) {
        self.items = items
        self.selection = selection
        self.titleProvider = titleProvider
        self.isEdgeMinimized = isEdgeMinimized
        self.maxExpandedHeight = maxExpandedHeight
        self.availableFocusAbove = availableFocusAbove
        self.availableFocusBelow = availableFocusBelow
        self.verticalRatio = verticalRatio
        self.onSelect = onSelect
        self.onReselect = onReselect
        self.onFocusChanged = onFocusChanged
        self.onExpandFromEdge = onExpandFromEdge
        self.onMinimizeToEdge = onMinimizeToEdge
    }

    private var selectedIndex: Int {
        guard !items.isEmpty else { return 0 }
        if let selection, let idx = items.firstIndex(where: { $0.id == selection.id }) {
            return idx
        }
        return 0
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeUIView(context: Context) -> WheelHostView {
        let view = WheelHostView()
        view.maxExpandedHeight = maxExpandedHeight
        view.availableFocusAbove = availableFocusAbove
        view.availableFocusBelow = availableFocusBelow
        view.verticalRatio = verticalRatio
        context.coordinator.attach(to: view)
        syncCoordinator(context.coordinator)
        let titles = items.map(titleProvider)
        let ids = items.map(\.id).map { AnyHashable($0) }
        view.configure(itemIDs: ids, titles: titles, selectedIndex: selectedIndex, animated: false)
        view.setEdgeMinimized(isEdgeMinimized, animated: false)
        return view
    }

    public func updateUIView(_ uiView: WheelHostView, context: Context) {
        syncCoordinator(context.coordinator)
        uiView.maxExpandedHeight = maxExpandedHeight
        uiView.availableFocusAbove = availableFocusAbove
        uiView.availableFocusBelow = availableFocusBelow
        uiView.verticalRatio = verticalRatio
        let titles = items.map(titleProvider)
        let ids = items.map(\.id).map { AnyHashable($0) }
        uiView.configure(itemIDs: ids, titles: titles, selectedIndex: selectedIndex, animated: true)
        uiView.setEdgeMinimized(isEdgeMinimized, animated: true)
    }

    public static func dismantleUIView(_ uiView: WheelHostView, coordinator: Coordinator) {
        coordinator.cancelFocusCollapse()
        uiView.stopAnimations()
    }

    private func syncCoordinator(_ coordinator: Coordinator) {
        coordinator.latestItems = items
        coordinator.onSelectCallback = onSelect
        coordinator.onReselectCallback = onReselect
        coordinator.onFocusChangedCallback = onFocusChanged
        coordinator.onExpandFromEdgeCallback = onExpandFromEdge
        coordinator.onMinimizeToEdgeCallback = onMinimizeToEdge
        coordinator.onSelectIndex = { [weak coordinator] idx in
            guard let coordinator, coordinator.latestItems.indices.contains(idx) else { return }
            coordinator.onSelectCallback?(coordinator.latestItems[idx])
        }
        coordinator.onReselectIndex = { [weak coordinator] idx in
            guard let coordinator, coordinator.latestItems.indices.contains(idx) else { return }
            coordinator.onReselectCallback?(coordinator.latestItems[idx])
        }
    }

    @MainActor
    public final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var latestItems: [Item] = []
        var onSelectCallback: ((Item) -> Void)?
        var onReselectCallback: ((Item) -> Void)?
        var onFocusChangedCallback: ((Bool) -> Void)?
        var onExpandFromEdgeCallback: (() -> Void)?
        var onMinimizeToEdgeCallback: (() -> Void)?
        var onSelectIndex: ((Int) -> Void)?
        var onReselectIndex: ((Int) -> Void)?

        weak var hostView: WheelHostView?
        private var edgeTapGesture: UITapGestureRecognizer?
        private var edgePanGesture: WheelDirectionalPanGestureRecognizer?
        private var edgeLongPressGesture: UILongPressGestureRecognizer?
        private var dismissPanGesture: WheelDirectionalPanGestureRecognizer?

        private let selectionFeedback = UISelectionFeedbackGenerator()
        private let impactFeedback = UIImpactFeedbackGenerator(style: .medium)
        private var lastDetentIndex = 0
        private var isLongPressing = false
        private var longPressStartY: CGFloat = 0
        private var longPressDidMoveInFocus = false
        private var didSummonDuringEdgePan = false
        private var hasExpandedFromVerticalDrag = false
        private var lastEdgePanY: CGFloat = 0
        private var didDismissDuringPan = false
        private var focusCollapseTask: Task<Void, Never>?

        func cancelFocusCollapse() {
            focusCollapseTask?.cancel()
            focusCollapseTask = nil
        }

        private func scheduleFocusCollapseIfIdle() {
            cancelFocusCollapse()
            guard let hostView, hostView.isDialFocused else { return }
            guard !isLongPressing, !hostView.scrollView.isDragging, !hostView.scrollView.isDecelerating else { return }
            focusCollapseTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self, let hostView = self.hostView else { return }
                guard !self.isLongPressing,
                      !hostView.scrollView.isDragging,
                      !hostView.scrollView.isDecelerating else { return }
                hostView.setFocused(false, previewIndex: hostView.committedIndex, animated: true)
                self.onFocusChangedCallback?(false)
                hostView.flushPendingEdgeMinimizedIfNeeded(animated: true)
            }
        }

        func attach(to view: WheelHostView) {
            hostView = view
            view.scrollView.delegate = self

            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            longPress.minimumPressDuration = 0.18
            longPress.allowableMovement = 14
            longPress.cancelsTouchesInView = false
            longPress.delegate = self
            view.scrollView.addGestureRecognizer(longPress)

            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            view.scrollView.addGestureRecognizer(tap)

            let edgeTap = UITapGestureRecognizer(target: self, action: #selector(handleEdgeTap(_:)))
            edgeTap.cancelsTouchesInView = false
            edgeTap.delegate = self
            view.addGestureRecognizer(edgeTap)
            edgeTapGesture = edgeTap

            let edgeLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handleEdgeLongPress(_:)))
            edgeLongPress.minimumPressDuration = 0.18
            edgeLongPress.allowableMovement = 10
            edgeLongPress.cancelsTouchesInView = false
            edgeLongPress.delegate = self
            view.addGestureRecognizer(edgeLongPress)
            edgeLongPressGesture = edgeLongPress

            let edgePan = WheelDirectionalPanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
            edgePan.cancelsTouchesInView = true
            edgePan.delegate = self
            view.addGestureRecognizer(edgePan)
            edgePanGesture = edgePan

            let dismissPan = WheelDirectionalPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
            dismissPan.cancelsTouchesInView = true
            dismissPan.delegate = self
            view.addGestureRecognizer(dismissPan)
            dismissPanGesture = dismissPan

            view.onEdgeStateSync = { [weak self] minimized in
                guard let self else { return }
                self.edgeTapGesture?.isEnabled = minimized
                if !self.hasExpandedFromVerticalDrag {
                    self.edgePanGesture?.isEnabled = minimized
                }
                if !self.isLongPressing {
                    self.edgeLongPressGesture?.isEnabled = minimized
                }
                self.dismissPanGesture?.isEnabled = !minimized
            }
            view.onFocusForcedReset = { [weak self] in
                guard let self else { return }
                self.cancelFocusCollapse()
                self.isLongPressing = false
                self.longPressDidMoveInFocus = false
                if let minimized = self.hostView?.isEdgeMinimized {
                    self.edgeLongPressGesture?.isEnabled = minimized
                }
                Task { @MainActor [weak self] in
                    self?.onFocusChangedCallback?(false)
                }
            }
        }

        public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let hostView else { return true }
            if gestureRecognizer === edgeTapGesture {
                return hostView.isEdgeMinimized && !hostView.isDialFocused && !isLongPressing
            }
            if gestureRecognizer === edgeLongPressGesture {
                return hostView.isEdgeMinimized && !hostView.isDialFocused && !hasExpandedFromVerticalDrag && !didSummonDuringEdgePan
            }
            if gestureRecognizer === edgePanGesture {
                return (hostView.isEdgeMinimized || hasExpandedFromVerticalDrag) && !hostView.isDialFocused && !isLongPressing
            }
            if gestureRecognizer === dismissPanGesture {
                guard !hostView.isEdgeMinimized, !hostView.isDialFocused, !isLongPressing, !hasExpandedFromVerticalDrag,
                      let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
                let velocity = pan.velocity(in: hostView)
                return velocity.x > 24 && abs(velocity.x) > abs(velocity.y) * 1.1
            }
            return !hostView.isEdgeMinimized
        }

        public func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let hostView else { return false }
            if gestureRecognizer === edgePanGesture || otherGestureRecognizer === edgePanGesture {
                return false
            }
            if gestureRecognizer === edgeLongPressGesture || otherGestureRecognizer === edgeLongPressGesture {
                return false
            }
            if gestureRecognizer === dismissPanGesture || otherGestureRecognizer === dismissPanGesture {
                return false
            }
            if gestureRecognizer === edgeTapGesture || otherGestureRecognizer === edgeTapGesture {
                return otherGestureRecognizer === edgePanGesture || gestureRecognizer === edgePanGesture
            }
            return otherGestureRecognizer === hostView.scrollView.panGestureRecognizer
                || gestureRecognizer === hostView.scrollView.panGestureRecognizer
        }

        @objc private func handleEdgeTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let hostView, hostView.isEdgeMinimized, !isLongPressing else { return }
            triggerEdgeSummon()
        }

        @objc private func handleEdgePan(_ gesture: UIPanGestureRecognizer) {
            guard let hostView, (hostView.isEdgeMinimized || hasExpandedFromVerticalDrag) else { return }
            guard !isLongPressing else { return }
            let locationY = gesture.location(in: hostView).y
            switch gesture.state {
            case .began:
                didSummonDuringEdgePan = false
                hasExpandedFromVerticalDrag = false
                lastEdgePanY = locationY
                selectionFeedback.prepare()
            case .changed:
                let deltaY = locationY - lastEdgePanY
                lastEdgePanY = locationY
                if !didSummonDuringEdgePan {
                    let translation = gesture.translation(in: hostView)
                    let velocity = gesture.velocity(in: hostView)
                    if abs(translation.y) >= 6 && abs(translation.y) >= abs(translation.x) * 0.85 {
                        hasExpandedFromVerticalDrag = true
                        didSummonDuringEdgePan = true
                        lastDetentIndex = hostView.clampedIndex(Int(round(hostView.currentContinuousIndex)))
                        triggerEdgeSummon()
                        hostView.applyContinuousDragDelta(translation.y)
                    } else if translation.x <= -7 || (velocity.x < -120 && abs(velocity.x) > abs(velocity.y)) {
                        didSummonDuringEdgePan = true
                        hasExpandedFromVerticalDrag = false
                        triggerEdgeSummon()
                    }
                } else if hasExpandedFromVerticalDrag {
                    hostView.applyContinuousDragDelta(deltaY)
                }
            case .ended, .cancelled, .failed:
                if hasExpandedFromVerticalDrag {
                    let target = hostView.snapToNearestItem(animated: true)
                    if target != hostView.committedIndex {
                        hostView.committedIndex = target
                        onSelectIndex?(target)
                    }
                }
                hasExpandedFromVerticalDrag = false
                didSummonDuringEdgePan = false
                edgePanGesture?.isEnabled = hostView.isEdgeMinimized
            default:
                break
            }
        }

        @objc private func handleDismissPan(_ gesture: UIPanGestureRecognizer) {
            guard let hostView, !hostView.isEdgeMinimized, !hostView.isDialFocused else { return }
            switch gesture.state {
            case .began:
                didDismissDuringPan = false
                selectionFeedback.prepare()
            case .changed:
                guard !didDismissDuringPan else { return }
                let translation = gesture.translation(in: hostView)
                let velocity = gesture.velocity(in: hostView)
                if translation.x >= 14 || (velocity.x > 180 && translation.x >= 6 && abs(velocity.x) > abs(velocity.y)) {
                    didDismissDuringPan = true
                    triggerEdgeDismiss()
                }
            case .ended:
                if !didDismissDuringPan {
                    let translation = gesture.translation(in: hostView)
                    let velocity = gesture.velocity(in: hostView)
                    if translation.x >= 18 || (velocity.x > 220 && translation.x > 4) {
                        triggerEdgeDismiss()
                    }
                }
                didDismissDuringPan = false
            case .cancelled, .failed:
                didDismissDuringPan = false
            default:
                break
            }
        }

        private func triggerEdgeSummon() {
            selectionFeedback.prepare()
            selectionFeedback.selectionChanged()
            onExpandFromEdgeCallback?()
        }

        private func triggerEdgeDismiss() {
            cancelFocusCollapse()
            isLongPressing = false
            longPressDidMoveInFocus = false
            selectionFeedback.prepare()
            selectionFeedback.selectionChanged()
            onMinimizeToEdgeCallback?()
        }

        @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard let hostView, !hostView.isEdgeMinimized || isLongPressing else { return }
            handleFocusLongPress(gesture, hostView: hostView, summonFromEdge: false)
        }

        @objc private func handleEdgeLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard let hostView, (hostView.isEdgeMinimized || isLongPressing) else { return }
            if gesture.state == .began {
                guard !hasExpandedFromVerticalDrag, !didSummonDuringEdgePan else { return }
            }
            handleFocusLongPress(gesture, hostView: hostView, summonFromEdge: true)
            if matchesTerminalState(gesture.state) {
                edgeLongPressGesture?.isEnabled = hostView.isEdgeMinimized
            }
        }

        private func matchesTerminalState(_ state: UIGestureRecognizer.State) -> Bool {
            state == .ended || state == .cancelled || state == .failed
        }

        private func handleFocusLongPress(
            _ gesture: UILongPressGestureRecognizer,
            hostView: WheelHostView,
            summonFromEdge: Bool
        ) {
            let location = gesture.location(in: hostView)
            switch gesture.state {
            case .began:
                cancelFocusCollapse()
                isLongPressing = true
                longPressStartY = location.y
                longPressDidMoveInFocus = false
                let anchorIdx = hostView.clampedIndex(Int(round(hostView.currentContinuousIndex)))
                lastDetentIndex = anchorIdx
                hostView.scrollToIndex(anchorIdx, animated: false)
                impactFeedback.prepare()
                selectionFeedback.prepare()
                impactFeedback.impactOccurred()
                hostView.setFocused(true, previewIndex: anchorIdx, animated: true)
                onFocusChangedCallback?(true)
                if summonFromEdge {
                    onExpandFromEdgeCallback?()
                }
            case .changed:
                guard hostView.isDialFocused else { return }
                if !longPressDidMoveInFocus && abs(location.y - longPressStartY) >= 8 {
                    longPressDidMoveInFocus = true
                }
                guard longPressDidMoveInFocus else { return }
                let idx = hostView.expandedItemIndex(atY: location.y)
                if idx != hostView.focusedPreviewIndex {
                    hostView.updateFocusedPreviewIndex(idx)
                    if idx != lastDetentIndex {
                        lastDetentIndex = idx
                        selectionFeedback.selectionChanged()
                        selectionFeedback.prepare()
                    }
                }
            case .ended, .cancelled, .failed:
                isLongPressing = false
                let target = hostView.focusedPreviewIndex ?? hostView.clampedIndex(Int(round(hostView.currentContinuousIndex)))
                longPressDidMoveInFocus = false
                hostView.scrollToIndex(target, animated: false)
                if target != hostView.committedIndex {
                    hostView.committedIndex = target
                    onSelectIndex?(target)
                }
                scheduleFocusCollapseIfIdle()
            default:
                break
            }
        }

        @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let hostView, !hostView.isEdgeMinimized, !isLongPressing else { return }
            cancelFocusCollapse()
            let tapPoint = gesture.location(in: hostView.stageView)
            guard let tappedIndex = hostView.nearestVisibleItemIndex(toY: tapPoint.y) else { return }
            if tappedIndex == hostView.committedIndex {
                scheduleFocusCollapseIfIdle()
                onReselectIndex?(tappedIndex)
                return
            }
            selectionFeedback.prepare()
            selectionFeedback.selectionChanged()
            hostView.committedIndex = tappedIndex
            hostView.scrollToIndex(tappedIndex, animated: true)
            onSelectIndex?(tappedIndex)
        }

        public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            cancelFocusCollapse()
            selectionFeedback.prepare()
            lastDetentIndex = hostView?.clampedIndex(Int(round(hostView?.currentContinuousIndex ?? 0))) ?? 0
        }

        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let hostView else { return }
            let contIdx = hostView.currentContinuousIndex
            hostView.layoutWheel(continuousIndex: contIdx)

            if scrollView.isDragging || scrollView.isDecelerating || hasExpandedFromVerticalDrag {
                let nearest = hostView.clampedIndex(Int(round(contIdx)))
                if nearest != lastDetentIndex {
                    lastDetentIndex = nearest
                    selectionFeedback.selectionChanged()
                    selectionFeedback.prepare()
                }
            }
        }

        public func scrollViewWillEndDragging(
            _ scrollView: UIScrollView,
            withVelocity velocity: CGPoint,
            targetContentOffset: UnsafeMutablePointer<CGPoint>
        ) {
            guard let hostView, hostView.itemCount > 0 else { return }
            let step = hostView.scrollStep
            let rawIdx = targetContentOffset.pointee.y / step
            let snapped = hostView.clampedIndex(Int(round(rawIdx)))
            targetContentOffset.pointee.y = CGFloat(snapped) * step
        }

        public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            guard !decelerate, !isLongPressing else { return }
            commitSettledIndex()
            scheduleFocusCollapseIfIdle()
        }

        public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            guard !isLongPressing else { return }
            commitSettledIndex()
            scheduleFocusCollapseIfIdle()
        }

        public func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            guard !isLongPressing else { return }
            scheduleFocusCollapseIfIdle()
        }

        private func commitSettledIndex() {
            guard let hostView else { return }
            let target = hostView.clampedIndex(Int(round(hostView.currentContinuousIndex)))
            let targetY = CGFloat(target) * hostView.scrollStep
            if abs(hostView.scrollView.contentOffset.y - targetY) > 0.5 {
                hostView.scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: true)
            }
            if target != hostView.committedIndex {
                hostView.committedIndex = target
                onSelectIndex?(target)
            }
        }
    }
}

@MainActor
private final class WheelDirectionalPanGestureRecognizer: UIPanGestureRecognizer {
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        preventedGestureRecognizer is UIPanGestureRecognizer
    }
}

@MainActor
public enum CategoryWheelLayout {
    public static func bottomPadding(
        containerHeight: CGFloat,
        wheelHeight: CGFloat,
        minBottomInset: CGFloat,
        verticalRatio: Double,
        topClearance: CGFloat = 10
    ) -> CGFloat {
        let clampedRatio = CGFloat(min(1.0, max(0.0, verticalRatio)))
        let maxBottom = max(minBottomInset, containerHeight - topClearance - wheelHeight)
        return minBottomInset + clampedRatio * (maxBottom - minBottomInset)
    }

    public static func focusVerticalBounds(
        containerHeight: CGFloat,
        wheelHeight: CGFloat,
        bottomPadding: CGFloat,
        minBottomInset: CGFloat,
        topClearance: CGFloat = 10
    ) -> (above: CGFloat, below: CGFloat) {
        let above = max(0, containerHeight - bottomPadding - wheelHeight - topClearance)
        let below = max(0, bottomPadding - minBottomInset)
        return (above, below)
    }
}

@MainActor
public final class WheelHostView: UIView {
    public static func compactWheelHeight(itemCount: Int, maxAvailableHeight: CGFloat = 680) -> CGFloat {
        guard itemCount > 1 else { return 64 }
        let visibleCount = min(itemCount, 6)
        let raw = CGFloat(visibleCount) * 38 + 24
        let maxSafe = max(156, maxAvailableHeight * 0.44)
        return min(raw, maxSafe)
    }
    let scrollView = UIScrollView()
    let stageView = UIView()
    private let edgeIndicatorView = UIView()
    private let edgeTopTick = UIView()
    private let edgeMainPill = UIView()
    private let edgeBottomTick = UIView()
    private let centerPointerDot = UIView()

    private var itemViews: [WheelItemView] = []
    private var minorTickViews: [UIView] = []
    private var currentItemIDs: [AnyHashable] = []
    private var currentTitles: [String] = []
    private var didInitialAlign = false
    private var lastBoundsSize: CGSize = .zero

    private(set) var isDialFocused = false
    private(set) var isEdgeMinimized = false
    private(set) var focusedPreviewIndex: Int?
    private var pendingEdgeMinimized: Bool?
    var maxExpandedHeight: CGFloat = 520
    var availableFocusAbove: CGFloat?
    var availableFocusBelow: CGFloat?
    var verticalRatio: Double = 0.0 {
        didSet {
            if abs(oldValue - verticalRatio) > 0.001 {
                setNeedsLayout()
            }
        }
    }

    var onEdgeStateSync: ((Bool) -> Void)?
    var onFocusForcedReset: (() -> Void)?

    private var focusProgress: CGFloat = 0
    private var focusVelocity: CGFloat = 0
    private var edgeMorphProgress: CGFloat = 0
    private var edgeMorphVelocity: CGFloat = 0
    private var springDisplayLink: CADisplayLink?
    private var lastSpringTimestamp: CFTimeInterval = 0

    let scrollStep: CGFloat = 38
    var committedIndex: Int = 0
    var itemCount: Int { currentItemIDs.count }

    var currentContinuousIndex: CGFloat {
        guard scrollStep > 0 else { return 0 }
        return scrollView.contentOffset.y / scrollStep
    }

    private var effectiveMaxFocusSpanHeight: CGFloat {
        if let above = availableFocusAbove, let below = availableFocusBelow {
            return max(bounds.height, bounds.height + above + below)
        }
        return maxExpandedHeight
    }

    private var expandedStep: CGFloat {
        guard itemCount > 1 else { return scrollStep }
        let usableSpan: CGFloat
        if availableFocusAbove != nil, availableFocusBelow != nil {
            usableSpan = max(120, effectiveMaxFocusSpanHeight - 76)
        } else {
            usableSpan = max(160, maxExpandedHeight - 160)
        }
        return max(30, min(46, usableSpan / CGFloat(itemCount - 1)))
    }

    private func restingFocalY(for height: CGFloat) -> CGFloat {
        let defaultMidY = height * 0.5
        let clampedRatio = CGFloat(min(1.0, max(0.0, verticalRatio)))
        let topAnchorY = min(defaultMidY, 44)
        return defaultMidY * (1 - clampedRatio) + topAnchorY * clampedRatio
    }

    private var expandedFirstCenterY: CGFloat {
        guard itemCount > 0 else { return bounds.midY }
        let span = CGFloat(max(0, itemCount - 1)) * expandedStep
        let minTopY: CGFloat = -(availableFocusAbove ?? max(0, maxExpandedHeight - bounds.height)) + 22
        let maxBottomY: CGFloat = bounds.height + (availableFocusBelow ?? 0) - 22
        let desiredCenterY = restingFocalY(for: bounds.height)
        let desiredBottomY = desiredCenterY + span * 0.5
        let clampedBottomY = min(maxBottomY, max(minTopY + span, desiredBottomY))
        return clampedBottomY - span
    }

    private var expandedContainerHeight: CGFloat {
        guard itemCount > 0 else { return Self.compactWheelHeight(itemCount: 0) }
        return max(bounds.height, CGFloat(max(0, itemCount - 1)) * expandedStep + 64)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false

        scrollView.backgroundColor = .clear
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bounces = true
        scrollView.alwaysBounceVertical = true
        scrollView.alwaysBounceHorizontal = false
        scrollView.isDirectionalLockEnabled = true
        scrollView.decelerationRate = .fast
        scrollView.contentInsetAdjustmentBehavior = .never
        addSubview(scrollView)

        stageView.backgroundColor = .clear
        stageView.isUserInteractionEnabled = false
        stageView.clipsToBounds = false
        stageView.layer.anchorPoint = CGPoint(x: 1.0, y: 0.5)
        addSubview(stageView)

        centerPointerDot.layer.cornerRadius = 2.25
        centerPointerDot.backgroundColor = tintColor.withAlphaComponent(0.82)
        stageView.addSubview(centerPointerDot)

        edgeIndicatorView.backgroundColor = .clear
        edgeIndicatorView.isUserInteractionEnabled = false
        edgeIndicatorView.layer.anchorPoint = CGPoint(x: 1.0, y: 0.5)
        edgeIndicatorView.isHidden = true
        addSubview(edgeIndicatorView)

        edgeTopTick.layer.cornerRadius = 1.25
        edgeMainPill.layer.cornerRadius = 2.0
        edgeBottomTick.layer.cornerRadius = 1.25
        edgeIndicatorView.addSubview(edgeTopTick)
        edgeIndicatorView.addSubview(edgeMainPill)
        edgeIndicatorView.addSubview(edgeBottomTick)
        updateEdgeIndicatorColors()

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (selfView: WheelHostView, _) in
            selfView.updateEdgeIndicatorColors()
            selfView.layoutWheel(continuousIndex: selfView.currentContinuousIndex)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func tintColorDidChange() {
        super.tintColorDidChange()
        centerPointerDot.backgroundColor = tintColor.withAlphaComponent(isDialFocused ? 1.0 : 0.82)
        updateEdgeIndicatorColors()
        layoutWheel(continuousIndex: currentContinuousIndex)
    }

    private func updateEdgeIndicatorColors() {
        let minorColor = UIColor.secondaryLabel.resolvedColor(with: traitCollection).withAlphaComponent(0.52)
        edgeTopTick.backgroundColor = minorColor
        edgeBottomTick.backgroundColor = minorColor
        edgeMainPill.backgroundColor = tintColor.withAlphaComponent(0.88)
    }

    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if isEdgeMinimized && !isDialFocused {
            let pillFrameInHost = edgeIndicatorView.convert(
                CGRect(x: -8, y: -2, width: 28, height: 110),
                to: self
            )
            return pillFrameInHost.contains(point)
        }

        var unionRect = CGRect.null
        for itemView in itemViews where !itemView.isHidden && itemView.alpha >= 0.04 {
            unionRect = unionRect.union(itemView.visualHitRect(in: self))
        }
        guard !unionRect.isNull else { return false }

        let minX = min(bounds.width - 20, unionRect.minX) - 2
        let maxX = bounds.width + 8
        let continuousHitRect = CGRect(
            x: minX,
            y: unionRect.minY - 2,
            width: max(22, maxX - minX),
            height: unionRect.height + 4
        )
        return continuousHitRect.contains(point)
    }

    func stopAnimations() {
        springDisplayLink?.invalidate()
        springDisplayLink = nil
    }

    func clampedIndex(_ raw: Int) -> Int {
        guard !currentItemIDs.isEmpty else { return 0 }
        return max(0, min(currentItemIDs.count - 1, raw))
    }

    func configure(itemIDs: [AnyHashable], titles: [String], selectedIndex: Int, animated: Bool) {
        let clampedSel = itemIDs.isEmpty ? 0 : max(0, min(itemIDs.count - 1, selectedIndex))
        let listChanged = (itemIDs != currentItemIDs || titles != currentTitles)
        if listChanged {
            if isDialFocused {
                setFocused(false, previewIndex: clampedSel, animated: false)
                onFocusForcedReset?()
            }
            currentItemIDs = itemIDs
            currentTitles = titles
            rebuildSubviews()
            committedIndex = clampedSel
            scrollView.alwaysBounceVertical = itemIDs.count > 1
            if bounds.height > 1 {
                updateScrollContentSize()
                scrollView.setContentOffset(CGPoint(x: 0, y: CGFloat(clampedSel) * scrollStep), animated: false)
                didInitialAlign = true
            }
            layoutWheel(continuousIndex: CGFloat(clampedSel))
        } else if committedIndex != clampedSel {
            committedIndex = clampedSel
            if !scrollView.isDragging && !scrollView.isDecelerating && !isDialFocused {
                scrollToIndex(clampedSel, animated: animated && didInitialAlign)
            } else {
                layoutWheel(continuousIndex: currentContinuousIndex)
            }
        }
    }

    private func rebuildSubviews() {
        for view in itemViews { view.removeFromSuperview() }
        itemViews.removeAll()
        for tick in minorTickViews { tick.removeFromSuperview() }
        minorTickViews.removeAll()

        for title in currentTitles {
            let itemView = WheelItemView(title: title)
            stageView.addSubview(itemView)
            itemViews.append(itemView)
        }

        let poolCount = currentTitles.count > 1 ? 36 : 0
        for _ in 0..<poolCount {
            let tick = UIView()
            tick.layer.cornerRadius = 0.6
            tick.isHidden = true
            stageView.addSubview(tick)
            minorTickViews.append(tick)
        }
        stageView.bringSubviewToFront(centerPointerDot)
    }

    private func updateScrollContentSize() {
        let extra = CGFloat(max(0, currentItemIDs.count - 1)) * scrollStep
        let targetSize = CGSize(width: bounds.width, height: bounds.height + extra)
        if scrollView.contentSize != targetSize {
            scrollView.contentSize = targetSize
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds

        let focalY = restingFocalY(for: bounds.height)
        let savedStageTransform = stageView.transform
        stageView.transform = .identity
        stageView.frame = bounds
        centerPointerDot.frame = CGRect(x: bounds.width - 4.5, y: focalY - 2.25, width: 4.5, height: 4.5)
        stageView.transform = savedStageTransform

        let savedEdgeTransform = edgeIndicatorView.transform
        edgeIndicatorView.transform = .identity
        edgeIndicatorView.frame = CGRect(x: bounds.width + 12 - 18, y: focalY - 53, width: 18, height: 106)
        edgeTopTick.frame = CGRect(x: 14.75, y: 6, width: 2.5, height: 10)
        edgeMainPill.frame = CGRect(x: 14, y: 21, width: 4, height: 64)
        edgeBottomTick.frame = CGRect(x: 14.75, y: 90, width: 2.5, height: 10)
        edgeIndicatorView.transform = savedEdgeTransform

        let sizeChanged = bounds.size != lastBoundsSize
        lastBoundsSize = bounds.size
        if sizeChanged && bounds.height > 1 {
            updateScrollContentSize()
            if !didInitialAlign {
                let targetY = CGFloat(committedIndex) * scrollStep
                scrollView.contentOffset = CGPoint(x: 0, y: targetY)
                didInitialAlign = true
            }
        }
        applyEdgeMorphVisuals()
        layoutWheel(continuousIndex: currentContinuousIndex)
    }

    func setEdgeMinimized(_ minimized: Bool, animated: Bool) {
        if minimized && isDialFocused {
            // Preserve the post-release focus hold and avoid mutating SwiftUI focus state synchronously inside updateUIView.
            pendingEdgeMinimized = true
            return
        }
        pendingEdgeMinimized = nil
        applyEdgeMinimizedState(minimized, animated: animated)
    }

    func flushPendingEdgeMinimizedIfNeeded(animated: Bool) {
        guard !isDialFocused, let pending = pendingEdgeMinimized else { return }
        pendingEdgeMinimized = nil
        applyEdgeMinimizedState(pending, animated: animated)
    }

    private func applyEdgeMinimizedState(_ minimized: Bool, animated: Bool) {
        guard isEdgeMinimized != minimized || (!animated && abs(edgeMorphProgress - (minimized ? 1 : 0)) > 0.001) else {
            return
        }
        isEdgeMinimized = minimized
        scrollView.isUserInteractionEnabled = !minimized
        onEdgeStateSync?(minimized)

        if animated {
            ensureSpringDisplayLinkRunning()
        } else {
            edgeMorphProgress = minimized ? 1 : 0
            edgeMorphVelocity = 0
            applyEdgeMorphVisuals()
        }
    }

    func setFocused(_ focused: Bool, previewIndex: Int? = nil, animated: Bool) {
        if let previewIndex {
            focusedPreviewIndex = clampedIndex(previewIndex)
        } else if focused && focusedPreviewIndex == nil {
            focusedPreviewIndex = clampedIndex(Int(round(currentContinuousIndex)))
        } else if !focused {
            focusedPreviewIndex = nil
        }

        let targetFocus: CGFloat = focused ? 1 : 0
        guard isDialFocused != focused || (!animated && abs(focusProgress - targetFocus) > 0.001) else {
            layoutWheel(continuousIndex: currentContinuousIndex)
            return
        }
        isDialFocused = focused

        if animated {
            ensureSpringDisplayLinkRunning()
        } else {
            focusProgress = targetFocus
            focusVelocity = 0
            layoutWheel(continuousIndex: currentContinuousIndex)
        }
    }

    func updateFocusedPreviewIndex(_ index: Int) {
        let clamped = clampedIndex(index)
        guard focusedPreviewIndex != clamped else { return }
        focusedPreviewIndex = clamped
        layoutWheel(continuousIndex: currentContinuousIndex)
    }

    private func ensureSpringDisplayLinkRunning() {
        guard springDisplayLink == nil else { return }
        lastSpringTimestamp = 0
        let link = CADisplayLink(target: self, selector: #selector(stepSprings(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        springDisplayLink = link
    }

    @objc private func stepSprings(_ link: CADisplayLink) {
        if lastSpringTimestamp == 0 {
            lastSpringTimestamp = link.timestamp
            return
        }
        let dt = min(1.0 / 30.0, max(1.0 / 240.0, link.timestamp - lastSpringTimestamp))
        lastSpringTimestamp = link.timestamp

        let focusTarget: CGFloat = isDialFocused ? 1 : 0
        let edgeTarget: CGFloat = isEdgeMinimized ? 1 : 0

        let focusSettled = stepDampedSpring(value: &focusProgress, velocity: &focusVelocity, target: focusTarget, stiffness: 320, damping: 30, dt: dt)
        let edgeSettled = stepDampedSpring(value: &edgeMorphProgress, velocity: &edgeMorphVelocity, target: edgeTarget, stiffness: 340, damping: 31, dt: dt)

        applyEdgeMorphVisuals()
        layoutWheel(continuousIndex: currentContinuousIndex)

        if focusSettled && edgeSettled {
            stopAnimations()
        }
    }

    private func stepDampedSpring(
        value: inout CGFloat,
        velocity: inout CGFloat,
        target: CGFloat,
        stiffness: CGFloat,
        damping: CGFloat,
        dt: CGFloat
    ) -> Bool {
        let displacement = value - target
        let acceleration = -stiffness * displacement - damping * velocity
        velocity += acceleration * dt
        value += velocity * dt

        if abs(value - target) < 0.001 && abs(velocity) < 0.005 {
            value = target
            velocity = 0
            return true
        }
        return false
    }

    private func applyEdgeMorphVisuals() {
        let p = max(0, min(1.15, edgeMorphProgress))
        let clampedP = max(0, min(1, p))

        // Wheel smoothly condenses horizontally and vertically toward the edge indicator midpoint.
        let stageScaleX = max(0.14, 1.0 - 0.82 * p)
        let stageScaleY = max(0.32, 1.0 - 0.56 * p)
        let stageTx = 10.0 * p
        let stageAlpha = max(0, min(1, 1.0 - pow(clampedP, 0.72) * 1.18))
        stageView.transform = CGAffineTransform(translationX: stageTx, y: 0).scaledBy(x: stageScaleX, y: stageScaleY)
        stageView.alpha = stageAlpha

        // Edge indicator emerges smoothly at exact visual symmetry (4pt from card edge, 4pt from screen edge).
        let indAlpha = max(0, min(1, (clampedP - 0.24) / 0.76))
        let indScaleX = max(0.85, 1.50 - 0.50 * p)
        let indScaleY = max(0.85, 1.62 - 0.62 * p)
        let indTx = -8.0 * (1.0 - p)
        edgeIndicatorView.transform = CGAffineTransform(translationX: indTx, y: 0).scaledBy(x: indScaleX, y: indScaleY)
        edgeIndicatorView.alpha = indAlpha
        edgeIndicatorView.isHidden = indAlpha < 0.005
    }

    func applyContinuousDragDelta(_ deltaY: CGFloat) {
        guard itemCount > 1 else { return }
        let maxY = CGFloat(max(0, itemCount - 1)) * scrollStep
        let currentY = scrollView.contentOffset.y
        let effectiveDelta: CGFloat
        if (currentY < 0 && deltaY > 0) || (currentY > maxY && deltaY < 0) {
            effectiveDelta = deltaY * 0.28
        } else {
            effectiveDelta = deltaY
        }
        scrollView.contentOffset.y = currentY - effectiveDelta
    }

    func snapToNearestItem(animated: Bool) -> Int {
        let target = clampedIndex(Int(round(currentContinuousIndex)))
        scrollToIndex(target, animated: animated)
        return target
    }

    func scrollToIndex(_ index: Int, animated: Bool) {
        let clamped = clampedIndex(index)
        let targetY = CGFloat(clamped) * scrollStep
        guard bounds.height > 1 else {
            committedIndex = clamped
            return
        }
        if abs(scrollView.contentOffset.y - targetY) > 0.5 {
            scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: animated)
        } else {
            layoutWheel(continuousIndex: CGFloat(clamped))
        }
    }

    private func expandedCenterY(for index: Int) -> CGFloat {
        expandedFirstCenterY + CGFloat(max(0, index)) * expandedStep
    }

    func expandedItemIndex(atY touchY: CGFloat) -> Int {
        guard itemCount > 0, expandedStep > 0 else { return 0 }
        let rawIdx = Int(round((touchY - expandedFirstCenterY) / expandedStep))
        return clampedIndex(rawIdx)
    }

    func nearestVisibleItemIndex(toY tapY: CGFloat) -> Int? {
        var bestIdx: Int?
        var bestDist: CGFloat = 26
        for (idx, view) in itemViews.enumerated() where !view.isHidden {
            let d = abs(view.center.y - tapY)
            if d < bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        return bestIdx
    }

    func layoutWheel(continuousIndex: CGFloat) {
        let width = bounds.width
        let height = bounds.height
        guard width > 1, height > 1 else { return }

        let f = max(0, min(1, focusProgress))
        let midY = restingFocalY(for: height)
        let itemWidth = max(60, width - 8)
        let upperHorizon = max(1.35, midY / scrollStep + 0.20)
        let lowerHorizon = max(2.35, (height - midY) / scrollStep + 0.15)
        let activeFocusIdx = CGFloat(focusedPreviewIndex ?? committedIndex)

        let restingNormal = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.84)
        let focusNormal = UIColor.white.withAlphaComponent(0.90)
        let restingTick = UIColor.secondaryLabel.resolvedColor(with: traitCollection)
        let focusTick = UIColor.white

        for (idx, itemView) in itemViews.enumerated() {
            let dist = CGFloat(idx) - continuousIndex
            let absDist = abs(dist)
            let horizon = dist < 0 ? upperHorizon : lowerHorizon

            if f <= 0.005 && absDist > horizon {
                itemView.isHidden = true
                continue
            }

            let compactY = midY + dist * scrollStep
            let expY = expandedCenterY(for: idx)
            let y = compactY * (1 - f) + expY * f

            // Smooth pure opacity attenuation in resting wheel mode scaled to current compact height.
            let compactAlpha: CGFloat
            if absDist <= 0.42 {
                compactAlpha = 1.0
            } else if absDist >= horizon {
                compactAlpha = 0
            } else {
                let normalized = (absDist - 0.42) / max(0.01, horizon - 0.42)
                compactAlpha = max(0, pow(1.0 - normalized, 1.38))
            }

            let focusDist = abs(CGFloat(idx) - activeFocusIdx)
            let isPreviewSelected = focusDist < 0.45
            let expandedAlpha: CGFloat = isPreviewSelected ? 1.0 : 0.88
            let alpha = compactAlpha * (1 - f) + expandedAlpha * f

            if alpha < 0.008 {
                itemView.isHidden = true
                continue
            }
            itemView.isHidden = false

            let compactHighlighted = absDist < 0.42
            let highlightStrength = (compactHighlighted ? (1 - f) : 0) + (isPreviewSelected ? f : 0)

            let restingScale: CGFloat = compactHighlighted ? 0.892 : 0.933
            let expandedScale: CGFloat = isPreviewSelected ? 1.02 : 1.0
            let scale = restingScale * (1 - f) + expandedScale * f
            itemView.applyWheelState(
                center: CGPoint(x: itemWidth * 0.5 - f * (isPreviewSelected ? 10 : 3), y: y),
                anchorRightX: itemWidth,
                alpha: alpha,
                highlightStrength: highlightStrength,
                focusProgress: f,
                scale: scale,
                restingNormalColor: restingNormal,
                focusNormalColor: focusNormal,
                accentColor: tintColor,
                restingTickColor: restingTick,
                focusTickColor: focusTick
            )
        }

        centerPointerDot.alpha = max(0, 1.0 - f * 1.6)
        centerPointerDot.backgroundColor = tintColor.withAlphaComponent(0.84)

        guard !minorTickViews.isEmpty, itemCount > 1 else { return }
        let minorVisibility = max(0, 1.0 - f * 1.45)
        guard minorVisibility > 0.01 else {
            for tick in minorTickViews { tick.isHidden = true }
            return
        }

        let minStep = max(0, Int(floor((continuousIndex - upperHorizon) * 4.0)))
        let maxStep = min((itemCount - 1) * 4, Int(ceil((continuousIndex + lowerHorizon) * 4.0)))
        var tickCursor = 0

        if minStep <= maxStep {
            for q in minStep...maxStep where q % 4 != 0 {
                guard tickCursor < minorTickViews.count else { break }
                let stepPos = CGFloat(q) * 0.25
                let dist = stepPos - continuousIndex
                let absDist = abs(dist)
                let horizon = dist < 0 ? upperHorizon : lowerHorizon
                guard absDist <= horizon else { continue }

                let tickView = minorTickViews[tickCursor]
                tickCursor += 1
                tickView.isHidden = false

                let y = midY + dist * scrollStep
                let normalized = min(1, absDist / horizon)
                let edgeAlpha = max(0, 1.0 - normalized) * minorVisibility
                tickView.frame = CGRect(x: itemWidth - 5, y: y - 0.6, width: 5, height: 1.2)
                tickView.backgroundColor = restingTick.withAlphaComponent(0.38 * edgeAlpha)
            }
        }
        while tickCursor < minorTickViews.count {
            minorTickViews[tickCursor].isHidden = true
            tickCursor += 1
        }
    }

    @MainActor
    private final class WheelItemView: UIView {
        private let label = UILabel()
        private let majorTick = UIView()
        private var lastBoldState = false
        private var didConfigureBounds = false
        private var measuredRestingWidth: CGFloat = 0

        init(title: String) {
            super.init(frame: .zero)
            backgroundColor = .clear
            isUserInteractionEnabled = false

            label.text = title
            label.font = UIFont.systemFont(ofSize: 18.0, weight: .medium)
            label.textAlignment = .right
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.80
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
            measuredRestingWidth = min(162, ceil(label.sizeThatFits(CGSize(width: 162, height: 36)).width))

            majorTick.layer.cornerRadius = 1.25
            addSubview(majorTick)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        private func updateBoundsIfNeeded() {
            guard !didConfigureBounds else { return }
            didConfigureBounds = true
            let width: CGFloat = 184
            let height: CGFloat = 36
            bounds = CGRect(x: 0, y: 0, width: width, height: height)
            label.frame = CGRect(x: 0, y: 0, width: width - 22, height: height)
            layer.anchorPoint = CGPoint(x: 1.0, y: 0.5)
        }

        func visualHitRect(in targetView: UIView) -> CGRect {
            updateBoundsIfNeeded()
            let scaleBoost: CGFloat = lastBoldState ? 1.28 : 1.0
            let textW = min(bounds.width - 22, max(20, measuredRestingWidth * scaleBoost))
            let minX = max(0, (bounds.width - 22) - textW - 6)
            let localRect = CGRect(x: minX, y: 2, width: (bounds.width - minX) + 4, height: bounds.height - 4)
            return convert(localRect, to: targetView)
        }

        func applyWheelState(
            center: CGPoint,
            anchorRightX: CGFloat,
            alpha: CGFloat,
            highlightStrength: CGFloat,
            focusProgress: CGFloat,
            scale: CGFloat,
            restingNormalColor: UIColor,
            focusNormalColor: UIColor,
            accentColor: UIColor,
            restingTickColor: UIColor,
            focusTickColor: UIColor
        ) {
            updateBoundsIfNeeded()
            let shiftX = center.x - (anchorRightX * 0.5)
            self.center = CGPoint(x: anchorRightX + shiftX, y: center.y)
            self.transform = CGAffineTransform(scaleX: scale, y: scale)

            let isHighlighted = highlightStrength > 0.5
            if isHighlighted != lastBoldState {
                lastBoldState = isHighlighted
                label.font = UIFont.systemFont(
                    ofSize: isHighlighted ? 23.0 : 18.0,
                    weight: isHighlighted ? .semibold : .medium
                )
            }

            let normalColor = Self.interpolateColor(from: restingNormalColor, to: focusNormalColor, t: focusProgress)
            let focusedHighlightColor = Self.interpolateColor(from: accentColor, to: .white, t: focusProgress * 0.16)
            label.textColor = isHighlighted ? focusedHighlightColor : normalColor
            label.alpha = alpha

            let tickW: CGFloat = isHighlighted ? 14.0 : (focusProgress > 0.4 ? 10.0 : 8.0)
            let tickH: CGFloat = isHighlighted ? 2.8 : 1.5
            majorTick.frame = CGRect(
                x: bounds.width - tickW,
                y: bounds.midY - tickH * 0.5,
                width: tickW,
                height: tickH
            )
            let idleTick = Self.interpolateColor(from: restingTickColor.withAlphaComponent(0.55), to: focusTickColor.withAlphaComponent(0.45), t: focusProgress)
            majorTick.backgroundColor = isHighlighted ? accentColor : idleTick
            majorTick.alpha = alpha
        }

        private static func interpolateColor(from: UIColor, to: UIColor, t: CGFloat) -> UIColor {
            let clamped = max(0, min(1, t))
            if clamped <= 0.001 { return from }
            if clamped >= 0.999 { return to }
            var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
            var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
            from.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
            to.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
            return UIColor(
                red: r1 + (r2 - r1) * clamped,
                green: g1 + (g2 - g1) * clamped,
                blue: b1 + (b2 - b1) * clamped,
                alpha: a1 + (a2 - a1) * clamped
            )
        }
    }
}

/// Full-screen background dimming veil shown while a category wheel is expanded in focus preview mode.
public struct CategoryWheelFocusScrim: View {
    public let isFocused: Bool

    public init(isFocused: Bool) {
        self.isFocused = isFocused
    }

    public var body: some View {
        Color.black
            .opacity(isFocused ? 0.48 : 0)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: isFocused)
    }
}

/// Shared bottom-right dock hosting `FloatingCategoryWheel` with native UIKit edge-morphing
/// and upward full-list focus expansion.
public struct CategoryWheelDock<Item: Identifiable & Hashable>: View where Item.ID: Hashable {
    public let items: [Item]
    public let selection: Item?
    public let titleProvider: (Item) -> String
    public let isEdgeMinimized: Bool
    public let maxExpandedHeight: CGFloat
    public let availableFocusAbove: CGFloat?
    public let availableFocusBelow: CGFloat?
    public let verticalRatio: Double
    public var onSelect: (Item) -> Void
    public var onReselect: ((Item) -> Void)?
    public var onFocusChanged: ((Bool) -> Void)?
    public var onExpandFromEdge: (() -> Void)?
    public var onMinimizeToEdge: (() -> Void)?

    public init(
        items: [Item],
        selection: Item?,
        titleProvider: @escaping (Item) -> String,
        isEdgeMinimized: Bool = false,
        maxExpandedHeight: CGFloat = 520,
        availableFocusAbove: CGFloat? = nil,
        availableFocusBelow: CGFloat? = nil,
        verticalRatio: Double = 0.0,
        onSelect: @escaping (Item) -> Void,
        onReselect: ((Item) -> Void)? = nil,
        onFocusChanged: ((Bool) -> Void)? = nil,
        onExpandFromEdge: (() -> Void)? = nil,
        onMinimizeToEdge: (() -> Void)? = nil
    ) {
        self.items = items
        self.selection = selection
        self.titleProvider = titleProvider
        self.isEdgeMinimized = isEdgeMinimized
        self.maxExpandedHeight = maxExpandedHeight
        self.availableFocusAbove = availableFocusAbove
        self.availableFocusBelow = availableFocusBelow
        self.verticalRatio = verticalRatio
        self.onSelect = onSelect
        self.onReselect = onReselect
        self.onFocusChanged = onFocusChanged
        self.onExpandFromEdge = onExpandFromEdge
        self.onMinimizeToEdge = onMinimizeToEdge
    }

    public var body: some View {
        let compactHeight = WheelHostView.compactWheelHeight(
            itemCount: items.count,
            maxAvailableHeight: maxExpandedHeight
        )

        FloatingCategoryWheel(
            items: items,
            selection: selection,
            titleProvider: titleProvider,
            isEdgeMinimized: isEdgeMinimized,
            maxExpandedHeight: maxExpandedHeight,
            availableFocusAbove: availableFocusAbove,
            availableFocusBelow: availableFocusBelow,
            verticalRatio: verticalRatio,
            onSelect: onSelect,
            onReselect: onReselect,
            onFocusChanged: onFocusChanged,
            onExpandFromEdge: onExpandFromEdge,
            onMinimizeToEdge: onMinimizeToEdge
        )
        .frame(width: 136, height: compactHeight, alignment: .trailing)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: compactHeight)
        .accessibilityLabel(isEdgeMinimized ? "呼出分类滚轮" : "分类滚轮")
    }
}

private struct BottomCategoryWheelModifier<Item: Identifiable & Hashable>: ViewModifier where Item.ID: Hashable {
    let isVisible: Bool
    let items: [Item]
    let selection: Item?
    let titleProvider: (Item) -> String
    let isEdgeMinimized: Bool
    let bottomInset: CGFloat
    let onSelect: (Item) -> Void
    let onReselect: ((Item) -> Void)?
    let onExpandFromEdge: (() -> Void)?
    let onMinimizeToEdge: (() -> Void)?

    @AppStorage(SettingsStore.categoryWheelVerticalOffsetRatioKey) private var verticalOffsetRatio: Double = 0.0
    @State private var containerHeight: CGFloat = 680
    @State private var isWheelFocused = false

    func body(content: Content) -> some View {
        let shouldShow = isVisible && items.count > 1
        let compactHeight = WheelHostView.compactWheelHeight(itemCount: items.count, maxAvailableHeight: containerHeight)
        let resolvedBottomPadding = CategoryWheelLayout.bottomPadding(
            containerHeight: containerHeight,
            wheelHeight: compactHeight,
            minBottomInset: bottomInset,
            verticalRatio: verticalOffsetRatio
        )
        let focusBounds = CategoryWheelLayout.focusVerticalBounds(
            containerHeight: containerHeight,
            wheelHeight: compactHeight,
            bottomPadding: resolvedBottomPadding,
            minBottomInset: bottomInset
        )
        content
            .onGeometryChange(for: CGFloat.self) { geo in
                geo.size.height
            } action: { _, newHeight in
                if newHeight > 1 {
                    containerHeight = newHeight
                }
            }
            .onChange(of: shouldShow) { _, visible in
                if !visible && isWheelFocused {
                    isWheelFocused = false
                }
            }
            .onDisappear {
                isWheelFocused = false
            }
            .overlay {
                if shouldShow {
                    CategoryWheelFocusScrim(isFocused: isWheelFocused)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Group {
                    if shouldShow {
                        CategoryWheelDock(
                            items: items,
                            selection: selection,
                            titleProvider: titleProvider,
                            isEdgeMinimized: isEdgeMinimized,
                            maxExpandedHeight: containerHeight,
                            availableFocusAbove: focusBounds.above,
                            availableFocusBelow: focusBounds.below,
                            verticalRatio: verticalOffsetRatio,
                            onSelect: onSelect,
                            onReselect: onReselect,
                            onFocusChanged: { focused in
                                isWheelFocused = focused
                            },
                            onExpandFromEdge: onExpandFromEdge,
                            onMinimizeToEdge: onMinimizeToEdge
                        )
                        .padding(.trailing, 16)
                        .padding(.bottom, resolvedBottomPadding)
                        .transition(
                            .opacity
                                .combined(with: .scale(scale: 0.84, anchor: .bottomTrailing))
                                .combined(with: .offset(y: 10))
                        )
                    }
                }
                .animation(.spring(response: 0.36, dampingFraction: 0.85), value: shouldShow)
            }
    }
}

public struct FloatingPublishButton: View {
    public let accessibilityLabel: String
    public let isEnabled: Bool
    public let action: () -> Void

    public init(
        accessibilityLabel: String = "发布动态",
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.accessibilityLabel = accessibilityLabel
        self.isEnabled = isEnabled
        self.action = action
    }

    public var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 48, height: 48)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(accessibilityLabel)
    }
}

public extension View {
    /// Attaches a bottom-right UIKit 120Hz flat vertical category wheel overlay
    /// with full-screen focus dim, smooth cloud insertion/removal, and scroll edge-morphing animations.
    func bottomCategoryWheel<Item: Identifiable & Hashable>(
        isVisible: Bool = true,
        items: [Item],
        selection: Item?,
        titleProvider: @escaping (Item) -> String,
        isEdgeMinimized: Bool = false,
        bottomInset: CGFloat = 12,
        onSelect: @escaping (Item) -> Void,
        onReselect: ((Item) -> Void)? = nil,
        onExpandFromEdge: (() -> Void)? = nil,
        onMinimizeToEdge: (() -> Void)? = nil
    ) -> some View where Item.ID: Hashable {
        modifier(
            BottomCategoryWheelModifier(
                isVisible: isVisible,
                items: items,
                selection: selection,
                titleProvider: titleProvider,
                isEdgeMinimized: isEdgeMinimized,
                bottomInset: bottomInset,
                onSelect: onSelect,
                onReselect: onReselect,
                onExpandFromEdge: onExpandFromEdge,
                onMinimizeToEdge: onMinimizeToEdge
            )
        )
    }
}


private struct ToolbarContainerWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

public extension EnvironmentValues {
    var toolbarContainerWidth: CGFloat? {
        get { self[ToolbarContainerWidthKey.self] }
        set { self[ToolbarContainerWidthKey.self] = newValue }
    }
}

private struct ToolbarContainerWidthReaderModifier: ViewModifier {
    @State private var width: CGFloat?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { geo in
                geo.size.width
            } action: { _, newWidth in
                if newWidth > 0, abs((width ?? 0) - newWidth) > 0.5 {
                    width = newWidth
                }
            }
            .environment(\.toolbarContainerWidth, width)
    }
}

public extension View {
    /// Captures the enclosing container width so top-bar `ToolbarCategoryStrip`s size dynamically
    /// without overflowing into the navigation bar's overflow menu.
    func measureToolbarContainerWidth() -> some View {
        modifier(ToolbarContainerWidthReaderModifier())
    }
}

/// Declarative horizontal space budget for `ToolbarCategoryStrip` based on neighboring bar items.
public struct ToolbarStripBudget: Sendable, Equatable {
    public var hasBackButton: Bool
    public var extraLeadingWidth: CGFloat
    public var trailingIconCount: Int
    public var trailingCustomWidth: CGFloat
    public var iPadMaxCap: CGFloat

    public init(
        hasBackButton: Bool = false,
        extraLeadingWidth: CGFloat = 0,
        trailingIconCount: Int = 0,
        trailingCustomWidth: CGFloat = 0,
        iPadMaxCap: CGFloat = 460
    ) {
        self.hasBackButton = hasBackButton
        self.extraLeadingWidth = extraLeadingWidth
        self.trailingIconCount = trailingIconCount
        self.trailingCustomWidth = trailingCustomWidth
        self.iPadMaxCap = iPadMaxCap
    }

    public func resolvedMaxWidth(forContainerWidth containerWidth: CGFloat) -> CGFloat {
        let hasTrailing = trailingIconCount > 0 || trailingCustomWidth > 0
        // Account for iOS 26 UINavigationBar horizontal margins, glass platter padding,
        // and trailing bar breathing room even when no trailing actions exist.
        let baseChrome: CGFloat = hasTrailing ? 72 : 68
        // Assumes `.minimal` icon-only back pill (~44pt + spacing); custom/leading items use extraLeadingWidth.
        let leadingReserved = (hasBackButton ? 58 : 0) + extraLeadingWidth
        let trailingIconsReserved: CGFloat
        if trailingIconCount <= 0 {
            trailingIconsReserved = 0
        } else {
            trailingIconsReserved = 44 + CGFloat(trailingIconCount - 1) * 50
        }
        let totalOverhead = baseChrome + leadingReserved + trailingIconsReserved + trailingCustomWidth
        return min(iPadMaxCap, max(136, floor(containerWidth - totalOverhead)))
    }
}

private struct MinimalBackButtonModifier: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .background {
                MinimalBackButtonObserver(isActive: isActive)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
    }
}

public extension View {
    /// Collapses the pushing screen's back button title to `.minimal` (chevron pill only) while
    /// this view displays a top-bar `ToolbarCategoryStrip`, restoring it on pop so unrelated
    /// destinations keep their native back button label.
    func c001MinimalBackButton(isActive: Bool = true) -> some View {
        modifier(MinimalBackButtonModifier(isActive: isActive))
    }
}

private struct MinimalBackButtonObserver: UIViewControllerRepresentable {
    let isActive: Bool

    func makeUIViewController(context: Context) -> ObserverViewController {
        let controller = ObserverViewController()
        controller.isActive = isActive
        return controller
    }

    func updateUIViewController(_ uiViewController: ObserverViewController, context: Context) {
        uiViewController.isActive = isActive
        uiViewController.reconcile()
    }

    static func dismantleUIViewController(_ uiViewController: ObserverViewController, coordinator: ()) {
        uiViewController.handleDismantle()
    }

    final class ObserverViewController: UIViewController {
        var isActive = true

        private weak var adjustedPreviousVC: UIViewController?
        private var savedDisplayMode: UINavigationItem.BackButtonDisplayMode = .default

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            reconcile()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            reconcile()
        }

        override func viewWillLayoutSubviews() {
            super.viewWillLayoutSubviews()
            reconcile()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            reconcile()
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if !isHostedInNavigationStack() {
                restoreIfNeeded()
            }
        }

        func handleDismantle() {
            restoreIfNeeded()
        }

        func reconcile() {
            guard isActive else {
                restoreIfNeeded()
                return
            }
            guard let host = enclosingNavigationChild(),
                  let nav = host.navigationController,
                  let idx = nav.viewControllers.firstIndex(of: host),
                  idx > 0 else {
                return
            }
            let prevVC = nav.viewControllers[idx - 1]
            if adjustedPreviousVC !== prevVC {
                restoreIfNeeded()
                adjustedPreviousVC = prevVC
                savedDisplayMode = prevVC.navigationItem.backButtonDisplayMode
            }
            if prevVC.navigationItem.backButtonDisplayMode != .minimal {
                prevVC.navigationItem.backButtonDisplayMode = .minimal
                nav.navigationBar.setNeedsLayout()
            }
        }

        private func restoreIfNeeded() {
            guard let prevVC = adjustedPreviousVC else { return }
            if prevVC.navigationItem.backButtonDisplayMode != savedDisplayMode {
                prevVC.navigationItem.backButtonDisplayMode = savedDisplayMode
                prevVC.navigationController?.navigationBar.setNeedsLayout()
            }
            adjustedPreviousVC = nil
        }

        private func enclosingNavigationChild() -> UIViewController? {
            var current: UIViewController? = parent ?? self
            while let candidate = current {
                if candidate.parent is UINavigationController {
                    return candidate
                }
                current = candidate.parent
            }
            return nil
        }

        private func isHostedInNavigationStack() -> Bool {
            guard let host = enclosingNavigationChild(),
                  let nav = host.navigationController else {
                return false
            }
            return nav.viewControllers.contains(host)
        }
    }
}

/// Native top-bar horizontal category strip designed for `ToolbarItem(placement: .topBarLeading)`.
/// Relies on the system iOS 26 navigation bar glass platter for native morphing transitions across Push/Pop,
/// and supports native long-press `UIMenu` expansion with continuous hold-drag selection directly from the platter.
public struct ToolbarCategoryStrip<Item: Identifiable & Hashable>: View where Item.ID: Hashable {
    public let items: [Item]
    public let selection: Item?
    public let titleProvider: (Item) -> String
    public var badgeProvider: ((Item) -> Int)?
    public var badgeRevision: Int
    public var maxWidth: CGFloat?
    public var budget: ToolbarStripBudget?
    public var onSelect: (Item) -> Void
    public var onReselect: ((Item) -> Void)?

    @Environment(\.toolbarContainerWidth) private var toolbarContainerWidth
    @State private var measuredContentWidth: CGFloat = 0

    public init(
        items: [Item],
        selection: Item?,
        titleProvider: @escaping (Item) -> String,
        badgeProvider: ((Item) -> Int)? = nil,
        badgeRevision: Int = 0,
        maxWidth: CGFloat? = nil,
        budget: ToolbarStripBudget? = nil,
        onSelect: @escaping (Item) -> Void,
        onReselect: ((Item) -> Void)? = nil
    ) {
        self.items = items
        self.selection = selection
        self.titleProvider = titleProvider
        self.badgeProvider = badgeProvider
        self.badgeRevision = badgeRevision
        self.maxWidth = maxWidth
        self.budget = budget
        self.onSelect = onSelect
        self.onReselect = onReselect
    }

    private var effectiveMaxWidth: CGFloat {
        let containerWidth = toolbarContainerWidth ?? Self.fallbackWindowWidth()
        if let budget {
            let budgeted = budget.resolvedMaxWidth(forContainerWidth: containerWidth)
            return maxWidth.map { min($0, budgeted) } ?? budgeted
        }
        return maxWidth ?? 256
    }

    private static func fallbackWindowWidth() -> CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        if let width = activeScene?.keyWindow?.bounds.width, width > 0 {
            return width
        }
        if let width = activeScene?.windows.first?.bounds.width, width > 0 {
            return width
        }
        if let width = activeScene?.screen.bounds.width, width > 0 {
            return width
        }
        return 390
    }

    public var body: some View {
        let _ = badgeRevision
        let maxAllowedWidth = effectiveMaxWidth
        let resolvedWidth = measuredContentWidth > 0 ? min(max(measuredContentWidth, 64), maxAllowedWidth) : maxAllowedWidth

        ToolbarCategoryStripMenuHost(
            preferredWidth: resolvedWidth,
            items: items,
            selectionID: selection?.id,
            titleProvider: titleProvider,
            badgeProvider: badgeProvider,
            badgeRevision: badgeRevision,
            onSelect: onSelect,
            onReselect: onReselect,
            onMeasureWidth: { newWidth in
                if abs(newWidth - measuredContentWidth) > 0.5 {
                    measuredContentWidth = newWidth
                }
            }
        )
        .frame(width: resolvedWidth, height: 38)
    }
}

@MainActor
@Observable
private final class ToolbarCategoryStripRenderModel<Item: Identifiable & Hashable> where Item.ID: Hashable {
    var items: [Item]
    var selectionID: Item.ID?
    var badgeRevision: Int
    var resolvedWidth: CGFloat

    @ObservationIgnored var titleProvider: (Item) -> String
    @ObservationIgnored var badgeProvider: ((Item) -> Int)?
    @ObservationIgnored var onSelect: (Item) -> Void
    @ObservationIgnored var onReselect: ((Item) -> Void)?
    @ObservationIgnored var onMeasureWidth: (CGFloat) -> Void

    init(
        items: [Item],
        selectionID: Item.ID?,
        badgeRevision: Int,
        resolvedWidth: CGFloat,
        titleProvider: @escaping (Item) -> String,
        badgeProvider: ((Item) -> Int)?,
        onSelect: @escaping (Item) -> Void,
        onReselect: ((Item) -> Void)?,
        onMeasureWidth: @escaping (CGFloat) -> Void
    ) {
        self.items = items
        self.selectionID = selectionID
        self.badgeRevision = badgeRevision
        self.resolvedWidth = resolvedWidth
        self.titleProvider = titleProvider
        self.badgeProvider = badgeProvider
        self.onSelect = onSelect
        self.onReselect = onReselect
        self.onMeasureWidth = onMeasureWidth
    }
}

private struct ToolbarCategoryStripContent<Item: Identifiable & Hashable>: View where Item.ID: Hashable {
    let model: ToolbarCategoryStripRenderModel<Item>
    @Namespace private var pillNamespace

    var body: some View {
        let _ = model.badgeRevision
        let currentSelectionID = model.selectionID
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(model.items) { item in
                        let isSelected = (currentSelectionID == item.id)
                        let unreadCount = model.badgeProvider?(item) ?? 0
                        Button {
                            if isSelected {
                                model.onReselect?(item)
                            } else {
                                withAnimation(.snappy(duration: 0.24)) {
                                    model.onSelect(item)
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(model.titleProvider(item))
                                    .font(.callout.weight(isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? Color(uiColor: .label) : Color(uiColor: .secondaryLabel))
                                    .lineLimit(1)
                                    .fixedSize()
                                if unreadCount > 0 {
                                    Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                                        .font(.caption2.weight(.bold))
                                        .monospacedDigit()
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.red, in: Capsule())
                                        .foregroundStyle(.white)
                                }
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.12))
                                        .matchedGeometryEffect(id: "toolbar-cat-pill", in: pillNamespace)
                                }
                            }
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(item.id)
                    }
                }
                .animation(.snappy(duration: 0.24), value: currentSelectionID)
                .onGeometryChange(for: CGFloat.self) { geo in
                    geo.size.width
                } action: { _, newWidth in
                    model.onMeasureWidth(newWidth)
                }
            }
            .frame(width: model.resolvedWidth, height: 38)
            .clipShape(Capsule())
            .onAppear {
                if let id = currentSelectionID {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onChange(of: model.selectionID) { _, newID in
                guard let newID else { return }
                withAnimation(.snappy(duration: 0.24)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }
}

private struct ToolbarCategoryStripMenuHost<Item: Identifiable & Hashable>: UIViewRepresentable where Item.ID: Hashable {
    let preferredWidth: CGFloat
    let items: [Item]
    let selectionID: Item.ID?
    let titleProvider: (Item) -> String
    let badgeProvider: ((Item) -> Int)?
    let badgeRevision: Int
    let onSelect: (Item) -> Void
    let onReselect: ((Item) -> Void)?
    let onMeasureWidth: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            renderModel: ToolbarCategoryStripRenderModel(
                items: items,
                selectionID: selectionID,
                badgeRevision: badgeRevision,
                resolvedWidth: preferredWidth,
                titleProvider: titleProvider,
                badgeProvider: badgeProvider,
                onSelect: onSelect,
                onReselect: onReselect,
                onMeasureWidth: onMeasureWidth
            )
        )
    }

    func makeUIView(context: Context) -> ToolbarCategoryMenuButton<ToolbarCategoryStripContent<Item>> {
        let rootView = ToolbarCategoryStripContent(model: context.coordinator.renderModel)
        let button = ToolbarCategoryMenuButton(rootView: rootView, initialWidth: preferredWidth)
        sync(button: button, coordinator: context.coordinator, transaction: Transaction(animation: nil))
        return button
    }

    func updateUIView(_ uiView: ToolbarCategoryMenuButton<ToolbarCategoryStripContent<Item>>, context: Context) {
        uiView.preferredWidth = preferredWidth
        sync(button: uiView, coordinator: context.coordinator, transaction: context.transaction)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: ToolbarCategoryMenuButton<ToolbarCategoryStripContent<Item>>,
        context: Context
    ) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.preferredWidth, height: 38)
    }

    private func sync(
        button: ToolbarCategoryMenuButton<ToolbarCategoryStripContent<Item>>,
        coordinator: Coordinator,
        transaction: Transaction
    ) {
        let model = coordinator.renderModel
        model.titleProvider = titleProvider
        model.badgeProvider = badgeProvider
        model.onSelect = onSelect
        model.onReselect = onReselect
        model.onMeasureWidth = onMeasureWidth

        if model.items != items {
            model.items = items
        }
        if model.badgeRevision != badgeRevision {
            model.badgeRevision = badgeRevision
        }
        if abs(model.resolvedWidth - preferredWidth) > 0.5 {
            model.resolvedWidth = preferredWidth
        }

        if model.selectionID != selectionID {
            if transaction.disablesAnimations {
                var tx = Transaction(animation: nil)
                tx.disablesAnimations = true
                withTransaction(tx) {
                    model.selectionID = selectionID
                }
            } else {
                let anim = transaction.animation ?? .snappy(duration: 0.24)
                withAnimation(anim) {
                    model.selectionID = selectionID
                }
            }
        }

        let hasMenu = items.count > 1
        button.isContextMenuInteractionEnabled = hasMenu
        guard hasMenu else {
            if button.menu != nil {
                button.menu = nil
            }
            return
        }

        if button.menu == nil {
            let dynamicElement = UIDeferredMenuElement.uncached { [weak coordinator] completion in
                MainActor.assumeIsolated {
                    completion(coordinator?.buildMenuActions() ?? [])
                }
            }
            button.menu = UIMenu(title: "", options: [], children: [dynamicElement])
        }
    }

    static func dismantleUIView(
        _ uiView: ToolbarCategoryMenuButton<ToolbarCategoryStripContent<Item>>,
        coordinator: Coordinator
    ) {
        coordinator.renderModel.onReselect = nil
        coordinator.renderModel.badgeProvider = nil
        coordinator.renderModel.items = []
        uiView.menu = nil
    }

    @MainActor
    final class Coordinator {
        let renderModel: ToolbarCategoryStripRenderModel<Item>

        init(renderModel: ToolbarCategoryStripRenderModel<Item>) {
            self.renderModel = renderModel
        }

        func buildMenuActions() -> [UIAction] {
            let selectedID = renderModel.selectionID
            return renderModel.items.enumerated().map { idx, item in
                let title = renderModel.titleProvider(item)
                let isSelected = (selectedID == item.id)
                let unread = renderModel.badgeProvider?(item) ?? 0
                let subtitle = unread > 0 ? (unread > 99 ? "99+ 条未读" : "\(unread) 条未读") : nil
                return UIAction(
                    title: title,
                    subtitle: subtitle,
                    state: isSelected ? .on : .off
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handleSelection(at: idx)
                    }
                }
            }
        }

        func handleSelection(at index: Int) {
            guard renderModel.items.indices.contains(index) else { return }
            let item = renderModel.items[index]
            if renderModel.selectionID == item.id {
                renderModel.onReselect?(item)
            } else {
                withAnimation(.snappy(duration: 0.24)) {
                    renderModel.onSelect(item)
                }
            }
        }
    }
}

@MainActor
private final class ToolbarCategoryMenuButton<Content: View>: UIButton {
    let hostingController: UIHostingController<Content>
    var preferredWidth: CGFloat {
        didSet {
            if abs(oldValue - preferredWidth) > 0.5 {
                invalidateIntrinsicContentSize()
            }
        }
    }
    private let openHaptic = UIImpactFeedbackGenerator(style: .medium)

    init(rootView: Content, initialWidth: CGFloat) {
        self.hostingController = UIHostingController(rootView: rootView)
        self.preferredWidth = initialWidth
        super.init(frame: CGRect(x: 0, y: 0, width: initialWidth, height: 38))
        backgroundColor = .clear
        clipsToBounds = false
        showsMenuAsPrimaryAction = false
        preferredMenuElementOrder = .fixed
        layer.cornerRadius = 19
        layer.cornerCurve = .continuous

        hostingController.view.backgroundColor = .clear
        hostingController.view.isUserInteractionEnabled = true
        hostingController.sizingOptions = []
        addSubview(hostingController.view)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: preferredWidth, height: 38)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height * 0.5
        if hostingController.view.frame != bounds {
            hostingController.view.frame = bounds
        }
    }

    // Let child SwiftUI Buttons and horizontal ScrollView handle taps and swipes natively;
    // UIButton's built-in contextMenuInteraction handles long-press -> continuous menu scrubbing.
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        false
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        openHaptic.prepare()
        openHaptic.impactOccurred()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// Compact circular avatar + two-line metadata + capsule follow button for collapsed navigation toolbars.
/// Uses positive internal padding so all elements remain strictly inside the iOS 26 UINavigationBar capsule platter.
public struct CollapsedNavEntityToolbar: ToolbarContent {
    public let avatarURL: String
    public let primaryLine: String
    public let secondaryLine: String
    public let isFollowed: Bool
    public let showFollowButton: Bool
    public let isDisabled: Bool
    public let fallbackSystemImage: String
    public let fallbackTint: Color
    public let onTapAvatar: () -> Void
    public let onTapFollow: () -> Void

    public init(
        avatarURL: String,
        primaryLine: String = "",
        secondaryLine: String = "",
        isFollowed: Bool,
        showFollowButton: Bool,
        isDisabled: Bool = false,
        fallbackSystemImage: String = "person.fill",
        fallbackTint: Color = .accentColor,
        onTapAvatar: @escaping () -> Void,
        onTapFollow: @escaping () -> Void
    ) {
        self.avatarURL = avatarURL
        self.primaryLine = primaryLine
        self.secondaryLine = secondaryLine
        self.isFollowed = isFollowed
        self.showFollowButton = showFollowButton
        self.isDisabled = isDisabled
        self.fallbackSystemImage = fallbackSystemImage
        self.fallbackTint = fallbackTint
        self.onTapAvatar = onTapAvatar
        self.onTapFollow = onTapFollow
    }

    public var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            HStack(spacing: 6) {
                Button(action: onTapAvatar) {
                    HStack(spacing: 6) {
                        AvatarView(
                            url: avatarURL,
                            size: 24,
                            fallbackSystemImage: fallbackSystemImage,
                            fallbackTint: fallbackTint
                        )

                        if !primaryLine.isEmpty || !secondaryLine.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                if !primaryLine.isEmpty {
                                    Text(primaryLine)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Color(uiColor: .label))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                if !secondaryLine.isEmpty {
                                    Text(secondaryLine)
                                        .font(.system(size: 10.5, weight: .regular))
                                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(maxWidth: 165, minHeight: 24, maxHeight: 24, alignment: .leading)
                            .clipped()
                            .layoutPriority(1)
                        }
                    }
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tint(.primary)
                .accessibilityLabel("回到顶部")

                if showFollowButton {
                    Button(action: onTapFollow) {
                        Text(isFollowed ? "已关注" : "关注")
                            .font(.system(size: 11.5, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .foregroundStyle(isFollowed ? Color(uiColor: .label) : Color.white)
                            .background(
                                isFollowed ? Color(uiColor: .tertiarySystemFill) : Color.accentColor,
                                in: Capsule()
                            )
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        isFollowed
                                            ? Color(uiColor: .separator).opacity(0.45)
                                            : Color.white.opacity(0.28),
                                        lineWidth: 0.8
                                    )
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(isDisabled)
                    .accessibilityLabel(isFollowed ? "取消关注" : "关注")
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
        }
    }
}

/// Lightweight scroll geometry snapshot used to match bottom category wheel visibility
/// with the native iOS 26 tab bar auto-minimize behavior.
public struct VerticalScrollMetrics: Equatable, Sendable {
    public let offset: CGFloat
    public let isAtBottom: Bool

    public init(offset: CGFloat, isAtBottom: Bool) {
        self.offset = offset
        self.isAtBottom = isAtBottom
    }

    public init(geometry: ScrollGeometry) {
        let topOffset = geometry.contentOffset.y + geometry.contentInsets.top
        let maxScrollable = max(
            0,
            geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom - geometry.containerSize.height
        )
        self.offset = topOffset
        self.isAtBottom = maxScrollable > 28 && (maxScrollable - topOffset) <= 28
    }
}

/// Coordinates high-frequency vertical scroll offsets for tabbed detail pages with a collapsible header.
/// Isolates `scrollOffset` inside an `@Observable` object so parent views and feed lists never re-evaluate while dragging.
@MainActor
@Observable
public final class EntityHeaderScrollCoordinator<TabKey: Hashable> {
    public static var defaultPinnedTopClearance: CGFloat { 0 }

    /// Active tab's vertical scroll offset. Read ONLY inside `PinnedEntityHeaderOverlay` transforms.
    public var scrollOffset: CGFloat = 0

    /// Measured unscaled height of the header card.
    public var headerHeight: CGFloat

    /// Measured height of the horizontal category strip.
    public var stripHeight: CGFloat

    /// Discrete collapsed flag with hysteresis for top-bar `CollapsedNavEntityToolbar`.
    public private(set) var isNavCollapsed: Bool = false

    /// Discrete edge-minimized state for the bottom-right category wheel on vertical scroll.
    public private(set) var isWheelEdgeMinimized: Bool = false

    /// Tabs that have been entered and should keep their `ScrollView` mounted to preserve scroll position.
    public var visitedTabs: Set<TabKey> = []

    @ObservationIgnored
    private var offsetsByTab: [TabKey: CGFloat] = [:]

    @ObservationIgnored
    private var previousScrollOffsetByTab: [TabKey: CGFloat] = [:]

    @ObservationIgnored
    private var isAtBottomByTab: [TabKey: Bool] = [:]

    @ObservationIgnored
    private var wheelManualExpandFloorOffset: CGFloat?

    @ObservationIgnored
    private var activeTab: TabKey?

    @ObservationIgnored
    private var autoExpandWheelOnScroll: Bool

    public init(
        initialHeaderHeight: CGFloat = 100,
        initialStripHeight: CGFloat = 52
    ) {
        let autoExpand = SettingsStore.isAutoExpandCategoryWheelEnabled
        self.headerHeight = initialHeaderHeight
        self.stripHeight = initialStripHeight
        self.autoExpandWheelOnScroll = autoExpand
        self.isWheelEdgeMinimized = !autoExpand
    }

    public func activateInitialTab(_ tab: TabKey, replacingPlaceholder: Bool = false) {
        visitedTabs.insert(tab)
        if activeTab == nil || replacingPlaceholder {
            activeTab = tab
        }
    }

    public func isTabMounted(_ tab: TabKey, index: Int, activeIndex: Int) -> Bool {
        visitedTabs.contains(tab) || abs(index - activeIndex) <= 1
    }

    public func evictTab(_ tab: TabKey) {
        visitedTabs.remove(tab)
    }

    public func topSpacerHeight(hasHeader: Bool = true, hasStrip: Bool = true) -> CGFloat {
        let clearance = hasHeader ? 0 : Self.defaultPinnedTopClearance
        let stripSpace = hasStrip ? max(stripHeight, 52) : 10
        return (hasHeader ? headerHeight : 0) + clearance + stripSpace
    }

    public func updateHeaderHeight(_ height: CGFloat, hasHeader: Bool) {
        guard hasHeader else {
            if headerHeight != 0 {
                var tx = Transaction(animation: nil)
                tx.disablesAnimations = true
                withTransaction(tx) {
                    headerHeight = 0
                    updateNavCollapsed(for: scrollOffset, animated: false)
                }
            }
            return
        }
        guard height > 1, abs(height - headerHeight) > 0.5 else { return }
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
            headerHeight = height
            updateNavCollapsed(for: scrollOffset, animated: false)
        }
    }

    public func updateStripHeight(_ height: CGFloat) {
        let clamped = max(0, height)
        guard abs(clamped - stripHeight) > 0.5 else { return }
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
            stripHeight = clamped
        }
    }

    public func recordScrollOffset(_ newOffset: CGFloat, for tab: TabKey) {
        recordScrollMetrics(VerticalScrollMetrics(offset: newOffset, isAtBottom: false), for: tab)
    }

    public func recordScrollMetrics(_ metrics: VerticalScrollMetrics, for tab: TabKey) {
        let newOffset = metrics.offset
        let prevOffset = previousScrollOffsetByTab[tab] ?? newOffset
        previousScrollOffsetByTab[tab] = newOffset
        offsetsByTab[tab] = newOffset
        isAtBottomByTab[tab] = metrics.isAtBottom
        guard tab == activeTab else { return }
        let collapseLimit = max(headerHeight + 24, 160)
        if newOffset <= collapseLimit || scrollOffset <= collapseLimit {
            if abs(newOffset - scrollOffset) > 0.5 || (newOffset <= 0 && scrollOffset > 0) {
                scrollOffset = newOffset
            }
        }
        updateNavCollapsed(for: newOffset, animated: true)
        updateWheelEdgeMinimized(offset: newOffset, delta: newOffset - prevOffset, isAtBottom: metrics.isAtBottom)
    }

    public func switchToTab(_ tab: TabKey) {
        visitedTabs.insert(tab)
        guard activeTab != tab else { return }
        activeTab = tab
        let saved = offsetsByTab[tab] ?? 0
        let savedAtBottom = isAtBottomByTab[tab] ?? false
        previousScrollOffsetByTab[tab] = saved
        if autoExpandWheelOnScroll {
            wheelManualExpandFloorOffset = savedAtBottom && saved > 18 ? saved : nil
        } else {
            wheelManualExpandFloorOffset = isWheelEdgeMinimized ? nil : saved
        }
        let collapseLimit = max(headerHeight + 24, 160)
        let visualTarget = saved > collapseLimit ? collapseLimit : saved
        withAnimation(.snappy(duration: 0.24)) {
            scrollOffset = visualTarget
            updateNavCollapsed(for: saved, animated: false)
            if autoExpandWheelOnScroll {
                isWheelEdgeMinimized = (saved > 60) && !savedAtBottom
            }
        }
    }

    public func syncAutoExpandWheel(_ enabled: Bool) {
        guard autoExpandWheelOnScroll != enabled else { return }
        autoExpandWheelOnScroll = enabled
        if enabled {
            let saved = activeTab.flatMap { offsetsByTab[$0] } ?? scrollOffset
            let savedAtBottom = activeTab.flatMap { isAtBottomByTab[$0] } ?? false
            wheelManualExpandFloorOffset = savedAtBottom && saved > 18 ? saved : nil
            let shouldMinimize = (saved > 60) && !savedAtBottom
            if isWheelEdgeMinimized != shouldMinimize {
                isWheelEdgeMinimized = shouldMinimize
            }
        } else {
            wheelManualExpandFloorOffset = nil
            if !isWheelEdgeMinimized {
                isWheelEdgeMinimized = true
            }
        }
    }

    public func expandWheel() {
        wheelManualExpandFloorOffset = activeTab.flatMap { offsetsByTab[$0] } ?? scrollOffset
        if isWheelEdgeMinimized {
            isWheelEdgeMinimized = false
        }
    }

    public func minimizeWheel() {
        wheelManualExpandFloorOffset = nil
        if !isWheelEdgeMinimized {
            isWheelEdgeMinimized = true
        }
    }

    private func updateWheelEdgeMinimized(offset: CGFloat, delta: CGFloat, isAtBottom: Bool) {
        if offset <= 18 || isAtBottom {
            if autoExpandWheelOnScroll {
                wheelManualExpandFloorOffset = (isAtBottom && offset > 18) ? offset : nil
                if isWheelEdgeMinimized {
                    isWheelEdgeMinimized = false
                }
            } else if !isWheelEdgeMinimized {
                let nextFloor = (isAtBottom && offset > 18) ? offset : 0
                wheelManualExpandFloorOffset = min(wheelManualExpandFloorOffset ?? nextFloor, nextFloor)
            }
            return
        }

        if delta > 0 {
            let canMinimizeFromFloor = wheelManualExpandFloorOffset.map { offset >= $0 + 28 }
                ?? (autoExpandWheelOnScroll ? (offset > 44 && delta > 2) : true)
            if canMinimizeFromFloor {
                wheelManualExpandFloorOffset = nil
                if !isWheelEdgeMinimized {
                    isWheelEdgeMinimized = true
                }
            }
        } else if delta < 0 {
            // Do not auto-expand mid-list on upward scroll; only lower any bottom/manual expand floor
            // while already expanded so reversing downward re-minimizes smoothly.
            if !isWheelEdgeMinimized, let floor = wheelManualExpandFloorOffset {
                wheelManualExpandFloorOffset = min(floor, offset)
            }
        }
    }

    private func updateNavCollapsed(for offset: CGFloat, animated: Bool) {
        guard headerHeight > 1 else {
            if isNavCollapsed {
                if animated {
                    withAnimation(.snappy(duration: 0.22)) {
                        isNavCollapsed = false
                    }
                } else {
                    isNavCollapsed = false
                }
            }
            return
        }
        let distance = max(1, headerHeight - Self.defaultPinnedTopClearance)
        let nextCollapsed: Bool
        if !isNavCollapsed && offset >= distance * 0.56 {
            nextCollapsed = true
        } else if isNavCollapsed && offset <= distance * 0.44 {
            nextCollapsed = false
        } else {
            return
        }
        if animated {
            withAnimation(.snappy(duration: 0.22)) {
                isNavCollapsed = nextCollapsed
            }
        } else {
            isNavCollapsed = nextCollapsed
        }
    }
}

private struct EntityHeaderFadeModifier<TabKey: Hashable>: ViewModifier {
    let coordinator: EntityHeaderScrollCoordinator<TabKey>
    let hasHeader: Bool
    let pinnedTopClearance: CGFloat

    func body(content: Content) -> some View {
        let distance = hasHeader ? max(1, coordinator.headerHeight - pinnedTopClearance) : 1
        let progress = min(1, max(0, coordinator.scrollOffset / distance))
        let fadeT = min(1, max(0, progress / 0.58))
        let smoothFade = fadeT * fadeT * (3 - 2 * fadeT)
        let opacity = Double(1 - smoothFade)
        let scale = 1 - 0.03 * progress

        content
            .scaleEffect(scale, anchor: .top)
            .opacity(opacity)
            .allowsHitTesting(progress < 0.50)
    }
}

private struct EntityHeaderCollapseOffsetModifier<TabKey: Hashable>: ViewModifier {
    let coordinator: EntityHeaderScrollCoordinator<TabKey>
    let hasHeader: Bool
    let pinnedTopClearance: CGFloat

    func body(content: Content) -> some View {
        let maxCollapse = hasHeader ? max(0, coordinator.headerHeight - pinnedTopClearance) : 0
        let collapseOffset = coordinator.scrollOffset < 0
            ? coordinator.scrollOffset
            : min(maxCollapse, coordinator.scrollOffset)
        let baseY: CGFloat = hasHeader ? 0 : pinnedTopClearance

        content
            .offset(y: baseY - collapseOffset)
    }
}

public struct PinnedEntityHeaderOverlay<TabKey: Hashable, Header: View, TabStrip: View>: View {
    public let coordinator: EntityHeaderScrollCoordinator<TabKey>
    public let hasHeader: Bool
    public let pinnedTopClearance: CGFloat
    @ViewBuilder public let header: Header
    @ViewBuilder public let tabStrip: TabStrip
    @Environment(AppState.self) private var appState

    public init(
        coordinator: EntityHeaderScrollCoordinator<TabKey>,
        hasHeader: Bool = true,
        pinnedTopClearance: CGFloat = EntityHeaderScrollCoordinator<TabKey>.defaultPinnedTopClearance,
        @ViewBuilder header: () -> Header,
        @ViewBuilder tabStrip: () -> TabStrip
    ) {
        self.coordinator = coordinator
        self.hasHeader = hasHeader
        self.pinnedTopClearance = pinnedTopClearance
        self.header = header()
        self.tabStrip = tabStrip()
    }

    public var body: some View {
        VStack(spacing: 0) {
            if hasHeader {
                header
                    .background {
                        GeometryReader { geo in
                            Color.clear
                                .onAppear {
                                    coordinator.updateHeaderHeight(geo.size.height, hasHeader: true)
                                }
                                .onChange(of: geo.size.height) { _, h in
                                    coordinator.updateHeaderHeight(h, hasHeader: true)
                                }
                        }
                    }
                    .modifier(EntityHeaderFadeModifier(
                        coordinator: coordinator,
                        hasHeader: hasHeader,
                        pinnedTopClearance: pinnedTopClearance
                    ))
            } else {
                Color.clear
                    .frame(height: 0)
                    .onAppear {
                        coordinator.updateHeaderHeight(0, hasHeader: false)
                    }
            }

            tabStrip
                .background {
                    GeometryReader { geo in
                        Color.clear
                            .onAppear {
                                coordinator.updateStripHeight(geo.size.height)
                            }
                            .onChange(of: geo.size.height) { _, h in
                                coordinator.updateStripHeight(h)
                            }
                    }
                }
        }
        .modifier(EntityHeaderCollapseOffsetModifier(
            coordinator: coordinator,
            hasHeader: hasHeader,
            pinnedTopClearance: pinnedTopClearance
        ))
        .onAppear {
            coordinator.syncAutoExpandWheel(appState.settings.autoExpandCategoryWheelOnScroll)
        }
        .onChange(of: appState.settings.autoExpandCategoryWheelOnScroll) { _, enabled in
            coordinator.syncAutoExpandWheel(enabled)
        }
    }
}

public struct HorizontalPagerGeometry: Equatable, Sendable {
    public let containerWidth: CGFloat
    public let contentWidth: CGFloat
    public let offsetX: CGFloat

    public init(containerWidth: CGFloat, contentWidth: CGFloat, offsetX: CGFloat) {
        self.containerWidth = containerWidth
        self.contentWidth = contentWidth
        self.offsetX = offsetX
    }
}

/// Prevents SwiftUI `ScrollView(.horizontal)` `.scrollPosition(id:)` from snapping an initially non-first
/// default tab back to index 0 on first layout, and aligns the pager immediately without animation.
@MainActor
@Observable
public final class HorizontalPagerAligner {
    public var pendingTabID: String?
    @ObservationIgnored
    private var didAttemptResync = false

    public init() {}

    public func expectInitialTab(_ targetID: String?, firstTabID: String?) {
        if let targetID, let firstTabID, targetID != firstTabID {
            pendingTabID = targetID
            didAttemptResync = false
        } else {
            pendingTabID = nil
            didAttemptResync = false
        }
    }

    public func clear() {
        pendingTabID = nil
        didAttemptResync = false
    }

    public func shouldIgnoreScrolledChange(_ newID: String?) -> Bool {
        if let pending = pendingTabID, newID != pending {
            return true
        }
        pendingTabID = nil
        return false
    }

    public func syncIfNeeded(
        geometry: HorizontalPagerGeometry,
        tabIDs: [String],
        proxy: ScrollViewProxy,
        setScrolledID: @escaping @MainActor (String?) -> Void
    ) {
        guard let targetID = pendingTabID,
              geometry.containerWidth > 0,
              let targetIndex = tabIDs.firstIndex(of: targetID) else { return }
        let expectedX = CGFloat(targetIndex) * geometry.containerWidth
        guard geometry.contentWidth >= expectedX + geometry.containerWidth - 2 else { return }
        if abs(geometry.offsetX - expectedX) <= 2 {
            pendingTabID = nil
            return
        }
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
            proxy.scrollTo(targetID, anchor: .leading)
        }
        guard !didAttemptResync else { return }
        didAttemptResync = true
        Task { @MainActor [weak self] in
            var resetTx = Transaction(animation: nil)
            resetTx.disablesAnimations = true
            withTransaction(resetTx) {
                if self?.pendingTabID == targetID {
                    setScrolledID(nil)
                }
            }
            await Task.yield()
            guard let self, self.pendingTabID == targetID else { return }
            var jumpTx = Transaction(animation: nil)
            jumpTx.disablesAnimations = true
            withTransaction(jumpTx) {
                setScrolledID(targetID)
                proxy.scrollTo(targetID, anchor: .leading)
            }
            try? await Task.sleep(for: .milliseconds(350))
            if self.pendingTabID == targetID {
                self.pendingTabID = nil
            }
        }
    }
}

/// Explicitly binds the active vertical UIScrollView to its NavigationStack child UIViewController's
/// `setContentScrollView(_:for: .bottom)` so iOS 26 `.tabBarMinimizeBehavior(.onScrollDown)`
/// always tracks the currently active tab's vertical scroll view.
public struct ActiveContentScrollViewBinder: UIViewControllerRepresentable {
    public let isActive: Bool

    public init(isActive: Bool) {
        self.isActive = isActive
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeUIViewController(context: Context) -> BinderViewController {
        let controller = BinderViewController()
        controller.onLayoutOrAppear = { [weak coordinator = context.coordinator, weak controller] in
            guard let controller else { return }
            coordinator?.sync(from: controller, isActive: isActive)
        }
        return controller
    }

    public func updateUIViewController(_ uiViewController: BinderViewController, context: Context) {
        uiViewController.onLayoutOrAppear = { [weak coordinator = context.coordinator, weak uiViewController] in
            guard let uiViewController else { return }
            coordinator?.sync(from: uiViewController, isActive: isActive)
        }
        context.coordinator.sync(from: uiViewController, isActive: isActive)
    }

    @MainActor
    public final class Coordinator {
        func sync(from vc: UIViewController, isActive: Bool) {
            guard let scrollView = enclosingVerticalScrollView(for: vc.view) else { return }
            scrollView.scrollsToTop = isActive

            if isActive, let navChild = enclosingNavigationChild(for: vc) {
                if navChild.contentScrollView(for: .bottom) !== scrollView {
                    navChild.setContentScrollView(scrollView, for: .bottom)
                }
            }
        }

        private func enclosingVerticalScrollView(for view: UIView?) -> UIScrollView? {
            var current = view?.superview
            while let candidate = current {
                if let sv = candidate as? UIScrollView {
                    return sv
                }
                current = candidate.superview
            }
            return nil
        }

        private func enclosingNavigationChild(for vc: UIViewController) -> UIViewController? {
            var current: UIViewController? = vc
            while let candidate = current {
                if candidate.parent is UINavigationController {
                    return candidate
                }
                current = candidate.parent
            }
            return nil
        }
    }

    public final class BinderViewController: UIViewController {
        var onLayoutOrAppear: (@MainActor () -> Void)?

        public override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        public override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onLayoutOrAppear?()
        }

        public override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            onLayoutOrAppear?()
        }
    }
}
