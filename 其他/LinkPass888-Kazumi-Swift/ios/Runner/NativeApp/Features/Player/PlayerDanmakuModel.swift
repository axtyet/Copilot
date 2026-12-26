import Foundation

@Observable
final class PlayerDanmakuModel {
    var danmakuEnabled = true
    var danmakuDraft = ""
    var pausedForDanmakuInput = false
}
