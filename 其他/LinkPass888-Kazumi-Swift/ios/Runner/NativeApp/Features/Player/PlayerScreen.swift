import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

struct PlayerScreen: View {
    var bangumiID: Int
    var episode: Int
    var source: PlaybackSource?
    var resumeRoad: Int?
    var resumeFromHistory: Bool = false
    var resumeRule: String?

    @State var controller: PlayerController?
    @State var diagnosticPlayerID = String(UUID().uuidString.prefix(8)).lowercased()
    @State var surface = PlayerSurfaceModel()
    @State var menu = PlayerMenuModel()
    @State var episodes = PlayerEpisodePanelModel()
    @State var commentsModel = PlayerCommentsModel()
    @State var playback = PlayerPlaybackModel()
    @State var controls = PlayerControlModel()
    @State var danmaku = PlayerDanmakuModel()
    @State var feedback = PlayerSurfaceFeedbackModel()
    @State var volume = PlayerVolumeModel()
    @State var pointer = PlayerPointerModel()
    @State var proxyURL: String?
    @State var surfaceWidth: CGFloat = 0
    @State var sheetPresentedInFullscreen = false
    @State var sheetClosing = false
    @State var containerSize: CGSize = .zero
    @State var containerInsets = EdgeInsets()
    @State var portraitSafeInsetsSnapshot = EdgeInsets()
    @State var landscapeSafeInsetsSnapshot = EdgeInsets()
    @State var windowSize: CGSize = .zero
    @State var lastOrientationResult = String(localized: "未请求")
    @State var danmakuFieldFocused = false

    @State var playerAreaWindowFrame: CGRect = .zero
    @State var lastOtherAudioPlaying: Bool?
    @State var pausedByBackground = false
    @State var pictureInPicture: PictureInPictureController?
    @State var pictureInPictureActive = false
    @State var orientationRequestTask: Task<Void, Never>?
    @State var orientationGeneration = 0
    @State var orientationFailure = OrientationFailure()
    @State var landscapeExitArmed = false
    @State var landscapeExitSerial = 0
    @State var isFullscreen = false
    @State var sawLandscape = false
    @State var gesture = PlayerGestureModel()
    @State var skipPill = SkipSegmentPillModel()
    @State var bangumiInfo = PlayerBangumiInfoModel()

    @Environment(AppEnvironment.self) var environment
    @Environment(SettingsStore.self) var settings
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.dismiss) var dismiss
    @State var sceneIsActive = true

    var body: some View {
        timedFeedbackObservers
    }

}
