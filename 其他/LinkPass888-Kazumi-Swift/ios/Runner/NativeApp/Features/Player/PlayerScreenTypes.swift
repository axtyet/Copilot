import AVFoundation
import Foundation
import SwiftUI

enum PlayerAspectRatioMode: String, CaseIterable, Identifiable {
    case automatic
    case crop
    case stretch
    case ratio4x3

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: String(localized: "自动")
        case .crop: String(localized: "裁切填充")
        case .stretch: String(localized: "拉伸填充")
        case .ratio4x3: "4:3"
        }
    }

    var frameAspectRatio: CGFloat {
        self == .ratio4x3 ? 4.0 / 3.0 : 16.0 / 9.0
    }

    var fillMode: MPVPlayerContainer.MPVFillMode {
        switch self {
        case .automatic, .ratio4x3: .fit
        case .crop: .crop
        case .stretch: .stretch
        }
    }

    var videoAspectOverride: String {
        self == .ratio4x3 ? "4:3" : "no"
    }

    var videoGravity: AVLayerVideoGravity {
        switch self {
        case .automatic: .resizeAspect
        case .crop: .resizeAspectFill
        case .stretch, .ratio4x3: .resize
        }
    }
}

enum PlayerDetailTab: String, CaseIterable, Identifiable {
    case episodes = "选集"
    case comments = "评论"

    var id: String { rawValue }
}

enum PlayerSheet: String, Identifiable {
    case danmakuSettings
    case danmakuSource
    case airPlay
    case syncPlay
    case videoInfo

    var id: String { rawValue }
}
