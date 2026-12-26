import Foundation

@Observable
final class PlayerVolumeModel {
    var volumeObserver: NSKeyValueObservation?
    var volumeSliderObserver: NSKeyValueObservation?
    var isObservingVolume = false
    var lastShownVolume: Double = -1
}
