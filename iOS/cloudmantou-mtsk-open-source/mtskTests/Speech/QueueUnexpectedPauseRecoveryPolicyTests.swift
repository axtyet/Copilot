import Foundation
import Testing
@testable import mtsk

@Suite("TTS queue unexpected pause recovery")
struct QueueUnexpectedPauseRecoveryPolicyTests {

    @Test func firstUnexpectedPauseAttemptsRecoveryOnceWithoutProgress() {
        let item = NSObject()
        let itemID = ObjectIdentifier(item)
        var policy = QueueUnexpectedPauseRecoveryPolicy()

        let initial = policy.shouldAttemptRecovery(itemID: itemID, playbackTime: 0)
        #expect(initial)
        let repeated = policy.shouldAttemptRecovery(itemID: itemID, playbackTime: 0)
        #expect(!repeated)
        let beforeThreshold = policy.shouldAttemptRecovery(itemID: itemID, playbackTime: 1.9)
        #expect(!beforeThreshold)
    }

    @Test func recoveryAllowedAgainAfterPlaybackProgresses() {
        let item = NSObject()
        let itemID = ObjectIdentifier(item)
        var policy = QueueUnexpectedPauseRecoveryPolicy()

        let initial = policy.shouldAttemptRecovery(itemID: itemID, playbackTime: 3)
        #expect(initial)
        let beforeThreshold = policy.shouldAttemptRecovery(itemID: itemID, playbackTime: 4)
        #expect(!beforeThreshold)
        let atThreshold = policy.shouldAttemptRecovery(itemID: itemID, playbackTime: 5)
        #expect(atThreshold)
    }

    @Test func nextSegmentGetsItsOwnRecoveryAttempt() {
        let first = NSObject()
        let second = NSObject()
        var policy = QueueUnexpectedPauseRecoveryPolicy()

        let firstAttempt = policy.shouldAttemptRecovery(itemID: ObjectIdentifier(first), playbackTime: 0)
        #expect(firstAttempt)
        let repeated = policy.shouldAttemptRecovery(itemID: ObjectIdentifier(first), playbackTime: 0)
        #expect(!repeated)
        let nextSegment = policy.shouldAttemptRecovery(itemID: ObjectIdentifier(second), playbackTime: 0)
        #expect(nextSegment)
    }

    @Test func manualResetAllowsRecoveryAtSamePosition() {
        let item = NSObject()
        let itemID = ObjectIdentifier(item)
        var policy = QueueUnexpectedPauseRecoveryPolicy()

        let initial = policy.shouldAttemptRecovery(itemID: itemID, playbackTime: 0)
        #expect(initial)
        let repeated = policy.shouldAttemptRecovery(itemID: itemID, playbackTime: 0)
        #expect(!repeated)
        policy.reset()
        let afterReset = policy.shouldAttemptRecovery(itemID: itemID, playbackTime: 0)
        #expect(afterReset)
    }
}

@Suite("TTS queue recovery confirmation")
struct QueueRecoveryConfirmationPolicyTests {

    private func outcome(
        isCurrentGeneration: Bool = true,
        isSameQueueItem: Bool = true,
        wantsPlayback: Bool = true,
        isPaused: Bool = true,
        isWaiting: Bool = false,
        hasWaitReason: Bool = false,
        startPlaybackTime: TimeInterval = 0,
        currentPlaybackTime: TimeInterval = 0
    ) -> QueueRecoveryConfirmationOutcome {
        QueueRecoveryConfirmationPolicy.outcome(
            isCurrentGeneration: isCurrentGeneration,
            isSameQueueItem: isSameQueueItem,
            wantsPlayback: wantsPlayback,
            isPaused: isPaused,
            isWaiting: isWaiting,
            hasWaitReason: hasWaitReason,
            startPlaybackTime: startPlaybackTime,
            currentPlaybackTime: currentPlaybackTime
        )
    }

    @Test func persistentPausedWithoutSecondNotificationSettlesPaused() {
        #expect(outcome() == .settlePaused)
        #expect(outcome(currentPlaybackTime: 0.1) == .settlePaused)
    }

    @Test func userPauseDuringConfirmationDoesNotNotifyAgain() {
        #expect(outcome(wantsPlayback: false) == .stale)
    }

    @Test func normalWaitingBufferingIsNotSettled() {
        #expect(outcome(isPaused: false, isWaiting: true) == .waiting)
    }

    @Test func progressedPlaybackIsNotSettled() {
        #expect(outcome(isPaused: false, currentPlaybackTime: 1) == .progressed)
        #expect(outcome(currentPlaybackTime: 0.5) == .progressed)
    }

    @Test func staleGenerationOrItemIsIgnored() {
        #expect(outcome(isCurrentGeneration: false) == .stale)
        #expect(outcome(isSameQueueItem: false) == .stale)
    }

    @Test func slowStartWithWaitReasonIsNotSettled() {
        // 条目未就绪 / 缓冲空：没有推进也不算假播放。
        #expect(outcome(hasWaitReason: true) == .waiting)
        #expect(outcome(isPaused: false, hasWaitReason: true) == .waiting)
    }

    @Test func progressBeatsWaitReason() {
        // 已经推进过就不再看等待理由，直接结束观察。
        #expect(outcome(hasWaitReason: true, currentPlaybackTime: 1) == .progressed)
        #expect(outcome(isWaiting: true, currentPlaybackTime: 1) == .progressed)
    }

    @Test func idleChecksAndBudgetThresholds() {
        #expect(!QueueRecoveryConfirmationPolicy.shouldSettle(idleChecks: 1))
        #expect(QueueRecoveryConfirmationPolicy.shouldSettle(idleChecks: 2))
        #expect(!QueueRecoveryConfirmationPolicy.isBudgetExhausted(waited: 7.9))
        #expect(QueueRecoveryConfirmationPolicy.isBudgetExhausted(waited: 8))
    }

    @Test func playingWithoutProgressKeepsObserving() {
        // 播放器声称在播（既没 paused 也没有等待理由）但时间没动：
        // 不能当成功提前退出观察，也不能结算成暂停。
        #expect(outcome(isPaused: false) == .observing)
        #expect(outcome(isPaused: false, currentPlaybackTime: 0.1) == .observing)
    }

    @Test func budgetCanBeInjectedForTests() {
        #expect(!QueueRecoveryConfirmationPolicy.isBudgetExhausted(waited: 0.1, budget: 0.15))
        #expect(QueueRecoveryConfirmationPolicy.isBudgetExhausted(waited: 0.15, budget: 0.15))
        // 不传预算时仍是策略默认的 8 秒。
        #expect(!QueueRecoveryConfirmationPolicy.isBudgetExhausted(waited: 7.9))
    }

    @Test func defaultTimingMatchesPolicyConstants() {
        let timing = QueueRecoveryConfirmationPolicy.Timing()
        #expect(timing.checkInterval == QueueRecoveryConfirmationPolicy.checkInterval)
        #expect(timing.stallBudget == QueueRecoveryConfirmationPolicy.stallBudget)
    }
}

@Suite("Now Playing rate policy")
struct NowPlayingRatePolicyTests {

    @Test func actuallyPlayingNeverPublishesPausedRate() {
        // 中断恢复竞态：意图标志还没翻回 true，但播放器已经出声，
        // 控制中心不能继续显示暂停（否则点播放会被当成无操作）。
        #expect(NowPlayingRatePolicy.rate(wantsPlayback: false, isActuallyPlaying: true, currentRate: 1.25) == 1.25)
    }

    @Test func bufferingWithPlaybackIntentKeepsRate() {
        #expect(NowPlayingRatePolicy.rate(wantsPlayback: true, isActuallyPlaying: false, currentRate: 1.5) == 1.5)
    }

    @Test func pausedPublishesZeroRate() {
        #expect(NowPlayingRatePolicy.rate(wantsPlayback: false, isActuallyPlaying: false, currentRate: 1.5) == 0)
    }
}
