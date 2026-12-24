import CoreGraphics
import Foundation

/// Finger-following page-turn decisions (pure, unit-tested).
///
/// The view owns the pixels (drag offset, animation); this policy owns the
/// release semantics: commit threshold, fling prediction, and what happens
/// when no neighbor page is rendered yet.
enum ReaderPageTurnPolicy {
    enum ReleaseOutcome: Equatable {
        /// A neighbor page is rendered: animate it in from the drag offset.
        case commitForward
        case commitBackward
        /// No neighbor rendered (chapter edge, pagination pending): fall back
        /// to the legacy turn path (sync-ensure, indicator, chapter load).
        /// Never silently swallows a chapter-crossing swipe.
        case legacyForward
        case legacyBackward
        /// Snap the dragged content back; touch nothing else.
        case cancel
    }

    /// Matches the tap detector: below this the gesture is still a tap.
    static let tapSlop: CGFloat = 10
    /// Above this ratio the gesture is vertical-dominant and must never
    /// become a page turn on release. The view locks this for the whole
    /// gesture; previews and release share the same verdict.
    static let directionLockRatio: CGFloat = 1.5
    /// Commit distance; enforces turning page only when dragged past halfway (50%).
    static func commitThreshold(containerWidth: CGFloat) -> CGFloat {
        max(24, max(containerWidth, 1) * 0.5)
    }

    // MARK: - Ordinary chapter boundary pan decision (普通章界手势请求判断)

    enum BoundaryChapterRequest: Equatable, Sendable {
        case none
        case previousChapter
        case nextChapter
    }

    /// 普通章界拖动手势（`boundaryPanGesture`）的最小主轴位移阈值。
    static let boundaryPanMinDistance: CGFloat = 32
    /// 普通章界请求的最小冷却间隔（严格大于 0.8 秒）。
    static let boundaryRequestCooldown: TimeInterval = 0.8

    /// 普通章界拖动是否允许开始识别（等价保留开始阶段按缓存条目是否为 nil 的判断）。
    static func shouldBeginBoundaryPan(
        currentPage: Int,
        pageCount: Int,
        hasPreviousAdjacentEntry: Bool,
        hasNextAdjacentEntry: Bool
    ) -> Bool {
        guard pageCount > 0 else { return false }
        if currentPage <= 0 && !hasPreviousAdjacentEntry {
            return true
        }
        if currentPage >= pageCount - 1 && !hasNextAdjacentEntry {
            return true
        }
        return false
    }

    /// 普通章界拖动结束时的章界请求判断（保留原数值与比较符：主轴严格大于副轴且 >= 32 pt）。
    static func boundaryChapterRequest(
        translation: CGPoint,
        isVerticalPaging: Bool,
        currentPage: Int,
        pageCount: Int,
        hasPreviousChapterPages: Bool,
        hasNextChapterPages: Bool
    ) -> BoundaryChapterRequest {
        guard pageCount > 0, translation.x.isFinite, translation.y.isFinite else {
            return .none
        }
        let axis = isVerticalPaging ? translation.y : translation.x
        let crossAxis = isVerticalPaging ? translation.x : translation.y
        guard abs(axis) > abs(crossAxis), abs(axis) >= boundaryPanMinDistance else {
            return .none
        }
        if axis < 0, currentPage >= pageCount - 1, !hasNextChapterPages {
            return .nextChapter
        }
        if axis > 0, currentPage <= 0, !hasPreviousChapterPages {
            return .previousChapter
        }
        return .none
    }
    /// Overscroll rubber-banding when nothing can turn that way.
    static let resistanceFactor: CGFloat = 0.25
    static let resistanceCap: CGFloat = 48

    /// Vertical-dominant drags are never page turns, even if the horizontal
    /// component alone would cross the commit threshold (e.g. dx=40, dy=200).
    static func isVerticalDominant(width: CGFloat, height: CGFloat) -> Bool {
        let ax = abs(width)
        let ay = abs(height)
        guard max(ax, ay) > tapSlop else { return false }
        return ay > ax * directionLockRatio
    }

    static func isVerticalDominant(translation: CGSize) -> Bool {
        isVerticalDominant(width: translation.width, height: translation.height)
    }

    static func decide(
        translation: CGFloat,
        predictedEndTranslation: CGFloat,
        containerWidth: CGFloat,
        hasForwardCandidate: Bool,
        hasBackwardCandidate: Bool
    ) -> ReleaseOutcome {
        let threshold = commitThreshold(containerWidth: containerWidth)
        if translation <= -threshold {
            return hasForwardCandidate ? .commitForward : .legacyForward
        }
        if translation >= threshold {
            return hasBackwardCandidate ? .commitBackward : .legacyBackward
        }
        return .cancel
    }

    /// Late-delivered page-appear callbacks must never move the visible
    /// selection. Appear closures capture their descriptor by value, so a
    /// transient view (e.g. page 0 rendered while selectedPageID was nil)
    /// can outlive the state that made it active (e.g. moveToLastPage after
    /// a backward chapter switch). Re-validate against live state at
    /// delivery time instead of trusting the captured flag.
    static func shouldDeliverPageAppear(
        appearingPageID: ReaderPageID,
        selectedPageID: ReaderPageID?,
        currentChapterID: String,
        currentPageIndex: Int
    ) -> Bool {
        if let selectedPageID {
            return appearingPageID == selectedPageID
        }
        return appearingPageID.chapterID == currentChapterID
            && appearingPageID.pageIndex == currentPageIndex
    }

    /// 相对最后一张已落定的页面计算目标，每次只渲染正在交接的两页。
    struct SlideTarget {
        private(set) var distance = 0
        private(set) var secondsPerPage: TimeInterval = 0.25
        private var lastTap: TimeInterval?

        mutating func tap(_ step: Int, at time: TimeInterval) {
            let interval = lastTap.map { time - $0 } ?? .infinity
            lastTap = time
            switch interval {
            case ..<0.11: secondsPerPage = 0.10
            case ..<0.16: secondsPerPage = 0.15
            case ..<0.24: secondsPerPage = 0.20
            default: secondsPerPage = 0.25
            }
            // 反向时先回到屏幕上的起始页，放弃尚未进入画面的目标。
            if distance * step < 0 {
                distance = 0
            } else {
                distance = ReaderPageTurnPolicy.accumulatedDelta(current: distance, step: step)
            }
        }

        mutating func landed(_ step: Int) { distance -= step }

        func duration(fractionRemaining: CGFloat) -> TimeInterval {
            max(1.0 / 120, secondsPerPage * Double(fractionRemaining))
        }
    }

    /// 由阅读会话持有，加载期间即使 SwiftUI 重建分页容器也不丢失请求。
    final class SlideChapterLoad {
        final class Request {
            let source: Int
            let step: Int
            var target: Int?
            var turns: SlideTarget
            fileprivate var succeeded = false
            fileprivate var resume: ((SlideTarget) -> Void)?

            init(source: Int, turns: SlideTarget) {
                self.source = source
                self.step = turns.distance.signum()
                self.turns = turns
            }
        }

        var pending: Request?

        func finish(_ request: Request, success: Bool) {
            guard pending === request else { return }
            guard success else { pending = nil; return }
            request.succeeded = true
            resumeIfReady(request)
        }

        func landed(_ request: Request, chapter: Int, page: Int, count: Int,
                    resume: @escaping (SlideTarget) -> Void) {
            guard pending === request else { return }
            guard chapter == request.target, count > 0,
                  page == (request.step > 0 ? 0 : count - 1) else { pending = nil; return }
            request.resume = resume
            resumeIfReady(request)
        }

        private func resumeIfReady(_ request: Request) {
            guard request.succeeded, let resume = request.resume else { return }
            pending = nil
            request.turns.landed(request.step)
            if request.turns.distance != 0 { resume(request.turns) }
        }
    }

    // MARK: - Rapid tap accumulation (动画未完成时的连点计数)

    /// 动画进行中相对翻页（点按下一页/上一页）的累计步数上限。足够大、
    /// 不会吞掉正常连点；足够小，避免手势卡住时排队无限跳页。
    static let maxPendingRelativeDelta = 4096

    enum RelativeDeltaLeg: Equatable {
        /// 章内整段步数一次跳完，队列清空。
        case goToPage(Int)
        /// 先落到章界页，剩余步数留待落地后继续（跨章续翻）。
        case goToPageKeepingRemainder(page: Int, remainder: Int)
        /// 已在章界页：跨入相邻章（或请求加载相邻章），剩余步数留待落地后继续。
        case crossChapter(remainder: Int)
        case none
    }

    /// 相对翻页步数累计：同向叠加、反向抵消，并封顶。
    static func accumulatedDelta(current: Int, step: Int) -> Int {
        let next = current + step
        return max(-maxPendingRelativeDelta, min(maxPendingRelativeDelta, next))
    }

    /// 把累计步数折算为本轮落地要走的一条腿。`currentPage` 是容器当前页
    /// （同章翻页时乐观值，见 MTSKReadPageContainer.gotoPageInternal）。
    static func relativeDeltaLeg(delta: Int, currentPage: Int, pageCount: Int) -> RelativeDeltaLeg {
        guard delta != 0, pageCount > 0 else { return .none }
        let current = max(0, min(currentPage, pageCount - 1))
        if delta > 0 {
            let remaining = pageCount - 1 - current
            if remaining <= 0 { return .crossChapter(remainder: delta - 1) }
            if delta <= remaining { return .goToPage(current + delta) }
            return .goToPageKeepingRemainder(page: pageCount - 1, remainder: delta - remaining)
        }
        if current <= 0 { return .crossChapter(remainder: delta + 1) }
        if -delta <= current { return .goToPage(current + delta) }
        return .goToPageKeepingRemainder(page: 0, remainder: delta + current)
    }

    /// Visual offset while dragging. Real candidates track the finger 1:1;
    /// missing neighbors get rubber-banded feedback instead of a dead stop.
    static func dragPreviewOffset(
        translation: CGFloat,
        hasCandidateInDragDirection: Bool
    ) -> CGFloat {
        guard !hasCandidateInDragDirection else { return translation }
        let capped = min(abs(translation), resistanceCap / resistanceFactor)
        return (translation >= 0 ? 1 : -1) * capped * resistanceFactor
    }

    // MARK: - Reader reduce-motion policy

    /// 集中计算阅读器翻页动画与手势的实际策略。
    /// 仅作用于阅读器翻页路径；其他 App 界面仍直接遵循系统减弱动态效果设置。
    struct MotionPolicy: Equatable, Sendable {
        let pageTurnAnimationEnabled: Bool
        let followsSystemReduceMotion: Bool
        let systemReduceMotionEnabled: Bool

        var effectiveReduceMotion: Bool {
            followsSystemReduceMotion && systemReduceMotionEnabled
        }

        var animatesSwipes: Bool {
            !effectiveReduceMotion
        }

        var animatesTapAndProgrammatic: Bool {
            pageTurnAnimationEnabled && !effectiveReduceMotion
        }

        func resolvesAnimated(_ requestedAnimated: Bool, isAppActive: Bool = true) -> Bool {
            requestedAnimated && isAppActive && !effectiveReduceMotion
        }
    }

    // MARK: - Non-animated swipe decision (减弱动态效果下的替代滑动手势)

    enum ReducedMotionSwipe {
        enum Decision: Equatable, Sendable {
            case none
            case next
            case previous
        }

        static let distanceFraction: CGFloat = 0.15
        static let minDistanceThreshold: CGFloat = 32
        static let maxDistanceThreshold: CGFloat = 72
        static let fastSwipeVelocityThreshold: CGFloat = 450
        static let fastSwipeMinDistance: CGFloat = 12
        static let axisDominanceRatio: CGFloat = 1.2
        /// 抬手时若反向速度达到该值，视为明确回拖取消；小于该值的微小抖动不误杀慢滑翻页。
        static let reverseCancelVelocityThreshold: CGFloat = 180
        /// 若同一手势曾先向反方向拉开超过该位移，再甩回略过原点，阻止其误触发反方向快滑。
        static let reverseExcursionBlockThreshold: CGFloat = 24

        static func distanceThreshold(axisLength: CGFloat) -> CGFloat {
            let safeLength = axisLength.isFinite ? max(axisLength, 0) : 0
            return min(maxDistanceThreshold, max(minDistanceThreshold, safeLength * distanceFraction))
        }

        static func shouldBegin(
            translation: CGPoint,
            velocity: CGPoint,
            isVerticalPaging: Bool
        ) -> Bool {
            guard translation.x.isFinite, translation.y.isFinite,
                  velocity.x.isFinite, velocity.y.isFinite else {
                return false
            }
            let primaryVelocity = abs(isVerticalPaging ? velocity.y : velocity.x)
            let crossVelocity = abs(isVerticalPaging ? velocity.x : velocity.y)
            if primaryVelocity > 0 || crossVelocity > 0 {
                return primaryVelocity >= crossVelocity * axisDominanceRatio
            }
            let primaryTranslation = abs(isVerticalPaging ? translation.y : translation.x)
            let crossTranslation = abs(isVerticalPaging ? translation.x : translation.y)
            if primaryTranslation > 0 || crossTranslation > 0 {
                return primaryTranslation >= crossTranslation * axisDominanceRatio
            }
            return false
        }

        static func decide(
            translation: CGPoint,
            velocity: CGPoint,
            axisLength: CGFloat,
            isVerticalPaging: Bool,
            oppositePeakExcursion: CGFloat = 0
        ) -> Decision {
            guard translation.x.isFinite, translation.y.isFinite,
                  velocity.x.isFinite, velocity.y.isFinite else {
                return .none
            }
            let primaryTranslation = isVerticalPaging ? translation.y : translation.x
            let crossTranslation = isVerticalPaging ? translation.x : translation.y
            let primaryVelocity = isVerticalPaging ? velocity.y : velocity.x

            guard primaryTranslation != 0,
                  abs(primaryTranslation) >= abs(crossTranslation) * axisDominanceRatio else {
                return .none
            }

            if primaryTranslation * primaryVelocity < 0,
               abs(primaryVelocity) >= reverseCancelVelocityThreshold {
                return .none
            }

            let threshold = distanceThreshold(axisLength: axisLength)
            let distanceEnough = abs(primaryTranslation) >= threshold
            let safeOppositePeak = oppositePeakExcursion.isFinite ? max(oppositePeakExcursion, 0) : 0
            let fastSwipe = abs(primaryVelocity) >= fastSwipeVelocityThreshold
                && abs(primaryTranslation) >= fastSwipeMinDistance
                && primaryTranslation * primaryVelocity > 0
                && safeOppositePeak < reverseExcursionBlockThreshold

            guard distanceEnough || fastSwipe else { return .none }
            return primaryTranslation < 0 ? .next : .previous
        }

        struct Tracker: Equatable, Sendable {
            private(set) var maxPositiveExcursion: CGFloat = 0
            private(set) var maxNegativeExcursion: CGFloat = 0
            private(set) var hasTriggered = false

            mutating func reset() {
                maxPositiveExcursion = 0
                maxNegativeExcursion = 0
                hasTriggered = false
            }

            mutating func begin(translation: CGPoint, isVerticalPaging: Bool) {
                reset()
                update(translation: translation, isVerticalPaging: isVerticalPaging)
            }

            mutating func update(translation: CGPoint, isVerticalPaging: Bool) {
                guard !hasTriggered, translation.x.isFinite, translation.y.isFinite else { return }
                let primary = isVerticalPaging ? translation.y : translation.x
                if primary > maxPositiveExcursion {
                    maxPositiveExcursion = primary
                } else if -primary > maxNegativeExcursion {
                    maxNegativeExcursion = -primary
                }
            }

            mutating func finish(
                translation: CGPoint,
                velocity: CGPoint,
                axisLength: CGFloat,
                isVerticalPaging: Bool
            ) -> Decision {
                guard !hasTriggered else { return .none }
                update(translation: translation, isVerticalPaging: isVerticalPaging)
                hasTriggered = true
                let primary = isVerticalPaging ? translation.y : translation.x
                let oppositePeak = primary < 0 ? maxPositiveExcursion : maxNegativeExcursion
                maxPositiveExcursion = 0
                maxNegativeExcursion = 0
                return ReducedMotionSwipe.decide(
                    translation: translation,
                    velocity: velocity,
                    axisLength: axisLength,
                    isVerticalPaging: isVerticalPaging,
                    oppositePeakExcursion: oppositePeak
                )
            }
        }
    }
}
