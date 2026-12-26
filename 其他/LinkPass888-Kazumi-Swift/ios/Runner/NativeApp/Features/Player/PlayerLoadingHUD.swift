import SwiftUI

struct PlayerLoadingHUD: View {
    var bytesPerSecond: Double = 0

    var info: String? = nil

    var reservesSpeedLine: Bool = true

    static let circleHeight: CGFloat = 20

    private var speedText: String? { Self.speedText(bytesPerSecond) }

    var body: some View {
        VStack(spacing: 8) {
            ProgressView()
                .tint(.white)
                .scaleEffect(1.2)
            if let info {
                Text(info)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
            }
            if reservesSpeedLine || speedText != nil {
                Text(speedText ?? "— KB/s")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
                    .animation(.easeOut(duration: 0.15), value: speedText)
            }
        }
        .shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 0)
    }

    static func speedText(_ bytesPerSecond: Double) -> String? {
        guard bytesPerSecond.isFinite, bytesPerSecond >= 1024 else { return nil }
        let megabytes = bytesPerSecond / 1024 / 1024
        if megabytes >= 1 {
            return String(format: "%.1f MB/s", megabytes)
        }
        return String(format: "%.0f KB/s", bytesPerSecond / 1024)
    }
}
