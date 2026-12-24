import Combine
import Foundation

/// 云端听书同意门闸：未授权时先弹同意页，用户同意后在页面关闭时重试被拦截的起播动作。
///
/// 在线阅读器与本地阅读器此前各维护一份「待重试动作 + 是否已同意 + 关闭时判断」的逻辑，
/// 这里收敛为一个对象：同意页本身会在用户点同意时写入授权存储，所以 `approve` 只登记状态。
@MainActor
final class ReaderCloudConsentGate: ObservableObject {
    @Published var pendingProfile: TTSProviderProfile?

    private var afterConsent: (() -> Void)?
    private var approved = false

    /// 已授权返回 true；未授权则登记重试动作并展示同意页，返回 false（调用方应直接返回）。
    func requireConsent(for profile: TTSProviderProfile, retry: @escaping () -> Void) -> Bool {
        guard CloudTTSConsentStore.shared.isGranted(for: profile) else {
            afterConsent = retry
            pendingProfile = profile
            return false
        }
        return true
    }

    /// 同意页点「同意并继续」后调用（授权存储已由同意页写入）。
    func approve() {
        guard pendingProfile != nil else { return }
        approved = true
    }

    /// 同意页关闭时调用：只有明确同意过才执行重试动作，拒绝或下滑关闭什么都不做。
    func presentationDidDismiss() {
        let action = afterConsent
        let didApprove = approved
        afterConsent = nil
        approved = false
        pendingProfile = nil
        if didApprove { action?() }
    }

    /// 起播已被取消时作废等待中的重试，避免页面关闭后迟到启动。
    func cancelPending() {
        afterConsent = nil
        approved = false
        pendingProfile = nil
    }
}
