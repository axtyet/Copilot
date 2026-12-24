import AVFAudio
import Foundation

enum SpeechAudioAnomalyLevel: String, Codable, Equatable, Sendable {
    /// Duration is within natural expressive bounds -> play and cache immediately.
    case normal
    /// Noticeably slower/faster than baseline, but still plausible expressive delivery
    /// (e.g. grieving slow line) -> keep audio, log diagnostic warning, do not discard.
    case suspicious
    /// Extreme outlier strongly indicative of prompt leakage, sentence repetition, or truncation
    /// -> discard director audio and fall back to basic synthesis (bounded to at most 1 retry).
    case severeOutlier
}

struct SpeechAudioAnomalyAssessment: Equatable, Sendable {
    let level: SpeechAudioAnomalyLevel
    let expectedDuration: TimeInterval
    let actualDuration: TimeInterval
    let durationRatio: Double
    let excessSeconds: TimeInterval
    let reason: String

    var shouldFallbackToBasic: Bool {
        level == .severeOutlier
    }
}

/// Lightweight client-side audio duration anomaly detector (zero network / zero cloud ASR).
/// Uses text weight, requested speed, and optional historical observed speech rate to separate
/// valid expressive pacing from extreme repetition/leakage/truncation outliers.
enum SpeechAudioAnomalyDetector {
    static let defaultBaselineCharsPerSecond: Double = 4.2
    static let minimumBaselineCharsPerSecond: Double = 2.5
    static let maximumBaselineCharsPerSecond: Double = 7.0
    static let maxAutomaticDirectorFallbackRetries: Int = 1

    static func assess(
        text: String,
        actualDuration: TimeInterval,
        speed: Double = 1.0,
        hadDirectorInstruction: Bool,
        historicalCharsPerSecond: Double? = nil
    ) -> SpeechAudioAnomalyAssessment {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let weight = max(SpeechCueTiming.cueWeight(trimmed), 1.0)
        let clampedRate = min(
            max(historicalCharsPerSecond ?? defaultBaselineCharsPerSecond, minimumBaselineCharsPerSecond),
            maximumBaselineCharsPerSecond
        ) * min(max(speed, 0.5), 2.0)
        let expected = max(weight / clampedRate, 0.7)
        let safeActual = max(actualDuration, 0.01)
        let ratio = safeActual / expected
        let excess = safeActual - expected

        // Severe truncation check (dropped prose).
        if weight >= 12, ratio <= 0.25, safeActual < 1.2 {
            return SpeechAudioAnomalyAssessment(
                level: hadDirectorInstruction ? .severeOutlier : .suspicious,
                expectedDuration: expected,
                actualDuration: safeActual,
                durationRatio: ratio,
                excessSeconds: excess,
                reason: "severe_truncation"
            )
        }

        // Severe over-length check (repetition or prompt leakage into audio).
        let isSevereOverlength: Bool
        if weight < 20 {
            isSevereOverlength = ratio >= 3.2 && excess >= 4.5
        } else {
            isSevereOverlength = ratio >= 2.0 && excess >= 5.5
        }

        if isSevereOverlength {
            return SpeechAudioAnomalyAssessment(
                level: hadDirectorInstruction ? .severeOutlier : .suspicious,
                expectedDuration: expected,
                actualDuration: safeActual,
                durationRatio: ratio,
                excessSeconds: excess,
                reason: "severe_overlength"
            )
        }

        // Noticeable but plausible expressive pacing (e.g. sad/slow line): flag as suspicious, never discard.
        if ratio >= 1.9 || (weight >= 8 && ratio <= 0.4) {
            return SpeechAudioAnomalyAssessment(
                level: .suspicious,
                expectedDuration: expected,
                actualDuration: safeActual,
                durationRatio: ratio,
                excessSeconds: excess,
                reason: ratio >= 1.9 ? "slow_expressive_or_drag" : "fast_delivery"
            )
        }

        return SpeechAudioAnomalyAssessment(
            level: .normal,
            expectedDuration: expected,
            actualDuration: safeActual,
            durationRatio: ratio,
            excessSeconds: excess,
            reason: "within_expected_range"
        )
    }

    static func measureDuration(of artifact: TTSAudioArtifact) -> TimeInterval? {
        if let explicit = artifact.duration, explicit > 0 {
            return explicit
        }
        guard !artifact.audioData.isEmpty else { return nil }
        guard let player = try? AVAudioPlayer(data: artifact.audioData), player.duration > 0 else {
            return nil
        }
        return player.duration
    }
}

/// Rolling EMA tracker for normal observed speech rate (weighted chars / sec) per session.
struct SpeechRateBaselineTracker: Sendable, Equatable {
    private(set) var observedCharsPerSecond: Double?
    private(set) var sampleCount: Int = 0

    mutating func recordNormalClip(text: String, duration: TimeInterval, speed: Double = 1.0) {
        let weight = SpeechCueTiming.cueWeight(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard weight >= 6, duration >= 0.6 else { return }
        let normalizedRate = (weight / duration) / min(max(speed, 0.5), 2.0)
        guard normalizedRate.isFinite,
              (SpeechAudioAnomalyDetector.minimumBaselineCharsPerSecond...SpeechAudioAnomalyDetector.maximumBaselineCharsPerSecond).contains(normalizedRate) else {
            return
        }
        if let current = observedCharsPerSecond {
            observedCharsPerSecond = current * 0.75 + normalizedRate * 0.25
        } else {
            observedCharsPerSecond = normalizedRate
        }
        sampleCount += 1
    }
}
