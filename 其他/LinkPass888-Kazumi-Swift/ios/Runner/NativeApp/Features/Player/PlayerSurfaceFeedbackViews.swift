import SwiftUI

struct PlayerLockButton: View {
    var feedback: PlayerSurfaceFeedbackModel
    var hitSize: CGFloat
    var symbolSize: CGFloat
    var onToggle: () -> Void

    var body: some View {
        PlayerIconButton(hitSize: hitSize) {
            onToggle()
        } content: {
            Image(systemName: feedback.isLocked ? "lock" : "lock.open")
                .playerIcon(pointSize: symbolSize, weight: .medium)
                .foregroundStyle(.white)
        }
        .accessibilityLabel(feedback.isLocked ? String(localized: "解锁画面") : String(localized: "锁定画面"))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
    }
}
