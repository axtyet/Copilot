import CoreGraphics

/// Swipe-up-from-bottom exit decisions (pure, unit-tested).
///
/// The UIKit host owns the recognizer; this policy owns where the swipe may
/// start, which movement may begin it, and whether a release exits. System
/// gestures are never deferred: when iOS claims a swipe for the home gesture
/// the recognizer is cancelled, and a cancelled swipe never exits.
enum ReaderSwipeUpExitPolicy {
    /// Start band above the bottom safe area (the home indicator strip on
    /// Face ID devices is part of the band; iOS wins any swipe it claims).
    static let startBandHeight: CGFloat = 72
    /// Upward travel that exits on release; matches the header pull-down.
    static let exitDistance: CGFloat = 72
    /// A fast flick may exit with less travel.
    static let flickDistance: CGFloat = 40
    static let flickVelocity: CGFloat = 1000
    /// Releasing while moving down faster than this means the user changed
    /// their mind on the way up.
    static let reverseCancelVelocity: CGFloat = 100
    /// Begin needs vertical-dominant upward movement; anything flatter stays
    /// with the page container (horizontal turns, page curl).
    static let beginDirectionRatio: CGFloat = 1
    /// Release needs the same vertical dominance as the page-turn axis lock
    /// (about 34° off vertical at most).
    static let exitDirectionRatio: CGFloat = ReaderPageTurnPolicy.directionLockRatio

    /// Only horizontal paging. In vertical paging (2) and
    /// continuous scrolling (3) an upward swipe already turns or scrolls.
    static func supportsTurnPageType(_ turnPageType: Int) -> Bool {
        turnPageType == 0
            || turnPageType == 1
            || turnPageType == MTSKReadPageContainer.paperTurnPageType
            || turnPageType == MTSKReadPageContainer.lightWipeTurnPageType
            || turnPageType == MTSKReadPageContainer.waterRippleTurnPageType
    }

    /// Everything that must hold before the recognizer may even track a
    /// touch. While the toolbar is visible its controls own the bottom edge
    /// and the reader already offers three other exits.
    static func isEnabled(
        isChromeVisible: Bool,
        hasActivePanel: Bool,
        hasBlockingIssue: Bool,
        isBusy: Bool,
        didRequestExit: Bool,
        popGestureMode: ReaderPopGestureMode,
        turnPageType: Int
    ) -> Bool {
        guard !isChromeVisible, !hasActivePanel, !hasBlockingIssue, !isBusy, !didRequestExit else { return false }
        // "Disabled" turns off every gesture exit. "Guarded" means "only with
        // the toolbar shown", which can never hold here, so it is not applied.
        guard popGestureMode != .disabled else { return false }
        return supportsTurnPageType(turnPageType)
    }

    static func isInStartBand(startY: CGFloat, containerHeight: CGFloat, bottomSafeInset: CGFloat) -> Bool {
        guard containerHeight > 0 else { return false }
        let bandTop = containerHeight - max(bottomSafeInset, 0) - startBandHeight
        return startY >= bandTop && startY <= containerHeight
    }

    /// Recognizer begin, checked once movement passes UIKit's pan slop.
    /// Translation decides; velocity is the fallback before any travel.
    static func shouldBegin(translation: CGPoint, velocity: CGPoint) -> Bool {
        let vector = translation == .zero ? velocity : translation
        return isUpward(vector, ratio: beginDirectionRatio)
    }

    static func shouldExit(translation: CGPoint, velocity: CGPoint) -> Bool {
        guard isUpward(translation, ratio: exitDirectionRatio),
              velocity.y <= reverseCancelVelocity else { return false }
        let rise = -translation.y
        if rise >= exitDistance { return true }
        return rise >= flickDistance && -velocity.y >= flickVelocity
    }

    /// 默认底部上滑退出拖动期间的实时悬浮提示状态，复用本策略的位移与方向阈值。
    static func liveHintState(translation: CGPoint) -> ReaderSwipeGestureHintState? {
        let rise = -translation.y
        guard rise > 2 else { return nil }
        let progress = min(max(rise / exitDistance, 0), 1)
        let isArmed = shouldExit(translation: translation, velocity: .zero)
        return ReaderSwipeGestureHintState(
            direction: .up,
            action: .exitReader,
            progress: progress,
            isArmed: isArmed
        )
    }

    private static func isUpward(_ vector: CGPoint, ratio: CGFloat) -> Bool {
        vector.y < 0 && abs(vector.y) > abs(vector.x) * ratio
    }
}
