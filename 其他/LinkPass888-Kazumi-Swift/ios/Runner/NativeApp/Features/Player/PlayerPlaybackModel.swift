import Foundation

@Observable
final class PlayerPlaybackModel {
    var playbackRate: Float = 1.0
    var isTemporarySpeed = false
    var rateBeforeTemporarySpeed: Float = 1.0
    var aspectRatioMode: PlayerAspectRatioMode = .automatic
}
