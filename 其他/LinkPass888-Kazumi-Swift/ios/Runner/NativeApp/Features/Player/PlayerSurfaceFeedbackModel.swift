import SwiftUI

@MainActor
@Observable
final class PlayerSurfaceFeedbackModel {
    var isLocked = false
    var unlockAffordanceShown = false
    var unlockAffordanceSerial = 0
    var screenshotFlash: CGFloat = 0
    var screenshotFlashSerial = 0
    var superResolutionHUD: String?
    var superResolutionHUDSerial = 0

    func showUnlockAffordance() {
        if !unlockAffordanceShown {
            withAnimation(.easeOut(duration: 0.2)) { unlockAffordanceShown = true }
        }
        unlockAffordanceSerial &+= 1
    }

    func cancelUnlockAffordance() {
        unlockAffordanceSerial &+= 1
        unlockAffordanceShown = false
    }

    func flashScreenshot() {
        screenshotFlash = 0
        screenshotFlashSerial &+= 1
        let serial = screenshotFlashSerial
        DispatchQueue.main.async { [weak self] in
            guard let self, serial == screenshotFlashSerial else { return }
            withAnimation(.linear(duration: 0.55)) { screenshotFlash = 1 }
        }
    }

    func flashSuperResolution(_ text: String) {
        withAnimation(.easeOut(duration: 0.15)) { superResolutionHUD = text }
        superResolutionHUDSerial &+= 1
    }
}
