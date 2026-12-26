import SwiftUI

@Observable
final class PlayerPointerModel {
    var hasDetectedPointer = false
    var lastHoverLocation: CGPoint?
    var pointerIdleHideArmed = false
    var pointerIdleHideSerial = 0
    var pointerCursorHidden = false
    var isHoveringVolumeControl = false
    var volumeHoverDismissArmed = false
    var volumeHoverDismissSerial = 0
}
