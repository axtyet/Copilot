import SwiftUI

@Observable
final class PlayerControlModel {
    var controlsVisible = true
    var isScrubbing = false
    var scrubValue: Double = 0
    var scrubFingerX: CGFloat = 0
    var isEditingSkipSeconds = false
    var skipSecondsInput = ""
    var skipSecondsError: String?

    func presentSkipSecondsDialog(currentSeconds: Int) {
        skipSecondsInput = "\(currentSeconds)"
        skipSecondsError = nil
        withAnimation(.easeOut(duration: 0.15)) {
            isEditingSkipSeconds = true
        }
    }
}
