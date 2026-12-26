import SwiftUI

@Observable
final class PlayerGestureModel {
    var surfacePressArmed = false
    var surfacePressSerial = 0
    var gestureHUD: GestureHUDValue?
    var seekHUD: Int?
    var playPauseHUD: String?
    var dragAxis: DragAxis?
    var dragValueStart: Double?
    var seekDragStart: Double?
    var seekDragTarget: Double?
    var dragOriginOffset: CGFloat = 0
    var hudHideSerial = 0
    var hudHideDelay: Double = 0.6
    var hudToastSerial = 0
    var lastLongPressAt: Date?
}
