// WASAPI peak meter for the Now Playing indicator.
#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <memory>
#include <optional>
#include <string>

namespace atrium {

inline constexpr float kAudioMeterSilenceThreshold = 0.0001f;
inline constexpr float kAudioMeterAsioFallbackPeak = 0.35f;
inline constexpr uint64_t kAudioMeterAsioFallbackDelayMs = 1500;

// An exclusive stream can report an active session while never providing a
// peak (#650). Once we see a real app peak, respect quiet passages in that
// session. A master peak alone says nothing about the player's meter.
struct AudioMeterFallback {
    std::optional<uint64_t> zeroSinceMs;
    bool metered = false;

    float Evaluate(bool playing, bool activeSession, float maxPeak, uint64_t nowMs)
    {
        const float peak = std::isfinite(maxPeak) ? std::clamp(maxPeak, 0.0f, 1.0f) : 0.0f;
        const bool signal = peak > kAudioMeterSilenceThreshold;
        metered = playing && activeSession && (metered || signal);
        if (!playing || metered || signal) {
            zeroSinceMs.reset();
            return peak;
        }
        if (!zeroSinceMs)
            zeroSinceMs = nowMs;
        return nowMs >= *zeroSinceMs && nowMs - *zeroSinceMs >= kAudioMeterAsioFallbackDelayMs ? kAudioMeterAsioFallbackPeak : peak;
    }
};

// Samples normalized audio peak levels (0.0..1.0) on the caller's MTA thread,
// matching a target playback app by AUMID or executable name across all active
// render endpoints, with master and ASIO/exclusive-mode silence fallback.
class AudioPeakMeter {
public:
    AudioPeakMeter();
    ~AudioPeakMeter();
    AudioPeakMeter(const AudioPeakMeter&) = delete;
    AudioPeakMeter& operator=(const AudioPeakMeter&) = delete;
    AudioPeakMeter(AudioPeakMeter&&) noexcept;
    AudioPeakMeter& operator=(AudioPeakMeter&&) noexcept;

    float Sample(const std::wstring& appIdOrExe, bool activePlaying = true);
    void ResetSilence();
    void Reset();

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace atrium
