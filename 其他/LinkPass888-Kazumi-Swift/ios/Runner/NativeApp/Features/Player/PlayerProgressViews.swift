import SwiftUI

// MARK: - 进度条与时间标签（Observation 隔离轻量视图）

struct PlayerScrubberView: View {
    let surface: PlayerSurfaceModel
    let isVisible: Bool
    let externalSeekTarget: Double?
    let height: CGFloat
    let skipSegments: SkipSegments
    let markerColor: Color
    @Binding var isScrubbing: Bool
    @Binding var scrubValue: Double
    @Binding var scrubFingerX: CGFloat
    let onScrub: (Bool) -> Void
    let formatTime: (Double) -> String

    var body: some View {
        if isVisible {
            let total = max(surface.duration, 0.001)
            let current = min(max(isScrubbing ? scrubValue : (externalSeekTarget ?? surface.currentTime), 0), total)
            let progress = total > 0 ? min(max(current / total, 0), 1) : 0
            let buffered = min(max(surface.bufferedTime, 0), total)
            let bufferedProgress = total > 0 ? min(max(buffered / total, 0), 1) : 0
            let markerRanges = [skipSegments.opening, skipSegments.ending].compactMap { $0 }

            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                let bubbleWidth: CGFloat = 72
                let bubbleX = min(max(scrubFingerX - bubbleWidth / 2, 0), max(width - bubbleWidth, 0))
                ZStack(alignment: .leading) {
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(.white.opacity(0.3))
                            .frame(height: 4)

                        Rectangle()
                            .fill(.white.opacity(0.55))
                            .frame(width: width * bufferedProgress, height: 4)

                        if surface.duration > 0, !markerRanges.isEmpty {
                            ForEach(Array(markerRanges.enumerated()), id: \.offset) { _, range in
                                let startRatio = min(max(range.start / total, 0), 1)
                                let endRatio = min(max(range.end / total, startRatio), 1)
                                let markerX = width * startRatio
                                let markerWidth = min(
                                    max(0, width - markerX),
                                    max(6, width * (endRatio - startRatio))
                                )
                                if markerWidth > 0 {
                                    Rectangle()
                                        .fill(markerColor)
                                        .frame(width: markerWidth, height: 4)
                                        .offset(x: markerX)
                                        .allowsHitTesting(false)
                                }
                            }
                        }

                        Rectangle()
                            .fill(.white)
                            .frame(width: width * progress, height: 4)
                    }
                    .frame(width: width, height: 4, alignment: .leading)
                    .clipShape(Capsule())

                    Color.clear
                        .contentShape(Rectangle())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isScrubbing { onScrub(true) }
                            let x = min(max(value.location.x, 0), width)
                            scrubFingerX = x
                            let ratio = x / width
                            scrubValue = Double(ratio) * total
                        }
                        .onEnded { _ in onScrub(false) }
                )
                .overlay(alignment: .topLeading) {
                    if isScrubbing {
                        Text(formatTime(scrubValue))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.black)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.92), in: Capsule())
                            .frame(width: bubbleWidth)
                            .offset(x: bubbleX, y: -20)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: height)
            .accessibilityElement()
            .accessibilityLabel(String(localized: "播放进度"))
            .accessibilityValue(formatTime(current))
        } else {
            Color.clear
                .frame(height: height)
                .allowsHitTesting(false)
        }
    }
}

struct PlayerCompactTimeLabelView: View {
    let surface: PlayerSurfaceModel
    let isVisible: Bool
    let externalSeekTarget: Double?
    let isScrubbing: Bool
    let scrubValue: Double
    let formatTime: (Double) -> String

    var body: some View {
        if isVisible {
            Text("\(formatTime(isScrubbing ? scrubValue : (externalSeekTarget ?? surface.currentTime))) / \(formatTime(surface.duration))")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
        } else {
            Text("00:00 / 00:00")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .hidden()
                .lineLimit(1)
                .fixedSize()
        }
    }
}

struct PlayerLandscapeProgressRowView: View {
    let surface: PlayerSurfaceModel
    let isVisible: Bool
    let externalSeekTarget: Double?
    let skipSegments: SkipSegments
    let markerColor: Color
    @Binding var isScrubbing: Bool
    @Binding var scrubValue: Double
    @Binding var scrubFingerX: CGFloat
    let onScrub: (Bool) -> Void
    let formatTime: (Double) -> String

    var body: some View {
        if isVisible {
            let hasHours = surface.duration >= 3600
            let timeMinWidth: CGFloat = hasHours ? 54 : 38

            HStack(spacing: 10) {
                Text(formatTime(isScrubbing ? scrubValue : (externalSeekTarget ?? surface.currentTime)))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .frame(minWidth: timeMinWidth, alignment: .leading)

                PlayerScrubberView(
                    surface: surface,
                    isVisible: true,
                    externalSeekTarget: externalSeekTarget,
                    height: 36,
                    skipSegments: skipSegments,
                    markerColor: markerColor,
                    isScrubbing: $isScrubbing,
                    scrubValue: $scrubValue,
                    scrubFingerX: $scrubFingerX,
                    onScrub: onScrub,
                    formatTime: formatTime
                )

                Text(formatTime(surface.duration))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .frame(minWidth: timeMinWidth, alignment: .trailing)
            }
            .padding(.horizontal, 2)
        } else {
            Color.clear
                .frame(height: 36)
                .allowsHitTesting(false)
        }
    }
}
