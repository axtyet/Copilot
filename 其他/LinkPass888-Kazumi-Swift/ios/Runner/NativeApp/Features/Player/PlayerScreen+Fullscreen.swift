import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    func toggleFullscreen() {
        if isFullscreen {
            exitFullscreen()
        } else if usesInlineFullscreen {
            surface.onBeginPinnedTransition?(hostWindowSize(fallback: containerSize))
            isFullscreen = true
        } else {
            surface.onBeginPinnedTransition?(fullscreenTransitionTargetSize)
            isFullscreen = true
            enterLandscape()
        }
        showControls()
        noteInteraction()
    }

    func enterLandscape() {
        requestOrientation(.landscapeRight)
    }

    var windowInterfaceOrientation: UIInterfaceOrientation? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        return scene?.effectiveGeometry.interfaceOrientation
    }

    var isWindowLandscape: Bool {
        windowInterfaceOrientation?.isLandscape ?? false
    }


    var needsPortraitOnExit: Bool {
        switch UIDevice.current.orientation {
        case .portrait, .portraitUpsideDown: return true
        default: return false
        }
    }

    var hostWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let scene else { return nil }
        return scene.windows.first { $0.isKeyWindow } ?? scene.windows.first
    }

    func hostWindowSize(fallback: CGSize) -> CGSize {
        guard let bounds = hostWindow?.bounds, bounds.width > 0, bounds.height > 0 else { return fallback }
        return bounds.size
    }

    static var hostScreen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.screen
    }

    var fullscreenTransitionTargetSize: CGSize {
        let window = hostWindowSize(fallback: containerSize)
        return CGSize(
            width: max(window.width, window.height),
            height: min(window.width, window.height)
        )
    }

    var exitTransitionTargetSize: CGSize {
        let total = containerSize
        guard total.width > 0, total.height > 0 else { return .zero }
        let ratio = max(playback.aspectRatioMode.frameAspectRatio, 0.1)
        if total.width > total.height {
            let sidebarWidth = min(total.width * 0.5, Self.wideSidebarWidth(for: total.width))
            let leftWidth = max(1, total.width - sidebarWidth)
            let idealPlayerHeight = (leftWidth / ratio).rounded()
            let maxPlayerHeight = max(180, total.height - Self.minWideInfoHeight)
            let playerHeight = min(total.height, min(idealPlayerHeight, maxPlayerHeight))
            return CGSize(width: leftWidth, height: playerHeight)
        }
        let playerHeight = min(
            (total.width / ratio).rounded(),
            (total.height * 0.65).rounded()
        )
        return CGSize(width: total.width, height: playerHeight)
    }

    func exitFullscreen() {
        guard isFullscreen else { return }
        if usesInlineFullscreen || !needsPortraitOnExit {
            surface.onBeginPinnedTransition?(exitTransitionTargetSize)
        } else {
            surface.onCancelFullscreenTransition?()
        }
        isFullscreen = false
        sawLandscape = false
        if !usesInlineFullscreen {
            if needsPortraitOnExit {
                requestOrientation(.portrait, releaseAfterSuccess: true)
            } else {
                releaseOrientation()
            }
        }
        showControls()
    }

    func releaseOrientation() {
        orientationRequestTask?.cancel()
        orientationGeneration += 1
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        OrientationLock.release(scene: scene)
        if let scene { notifyOrientationChange(in: scene) }
    }

    func requestOrientation(
        _ mask: UIInterfaceOrientationMask,
        releaseAfterSuccess: Bool = false
    ) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        OrientationLock.mask = mask
        notifyOrientationChange(in: scene)
        orientationRequestTask?.cancel()
        orientationGeneration += 1
        let generation = orientationGeneration
        let wantsLandscape = !mask.intersection(.landscape).isEmpty
        orientationRequestTask = Task { @MainActor in
            for attempt in 0..<12 {          // 12 × 250ms = 3 秒
                await Task.yield()
                guard !Task.isCancelled, generation == orientationGeneration else { return }
                if attempt == 0 || attempt == 4 {
                    notifyOrientationChange(in: scene)
                    let failure = orientationFailure
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { @Sendable error in
                        KazumiLogBuffer.player("requestGeometryUpdate rejected: \(error.localizedDescription)")
                        failure.record(generation: generation, message: String(localized: "转屏被系统拒绝"))
                    }
                }
                if let failure = orientationFailure.take(generation: generation) {
                    lastOrientationResult = failure
                }
                if scene.effectiveGeometry.interfaceOrientation.isLandscape == wantsLandscape {
                    lastOrientationResult = String(localized: "已转过去")
                    if wantsLandscape {
                        sawLandscape = true
                    }
                    if releaseAfterSuccess {
                        OrientationLock.release(scene: scene)
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, generation == orientationGeneration else { return }
            if !lastOrientationResult.hasPrefix(String(localized: "转屏被系统拒绝")) {
                lastOrientationResult = String(localized: "请求了但系统没转（等满 3 秒）")
            }
            isFullscreen = false
            OrientationLock.mask = OrientationLock.appDefault
        }
    }

    func notifyOrientationChange(in scene: UIWindowScene) {
        for window in scene.windows {
            Self.markOrientationDirty(window.rootViewController)
        }
    }

    static func markOrientationDirty(_ controller: UIViewController?) {
        guard let controller else { return }
        controller.setNeedsUpdateOfSupportedInterfaceOrientations()
        for child in controller.children {
            markOrientationDirty(child)
        }
        markOrientationDirty(controller.presentedViewController)
    }

}
