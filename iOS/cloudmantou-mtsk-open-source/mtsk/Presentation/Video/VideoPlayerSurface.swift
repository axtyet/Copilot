//
//  VideoPlayerSurface.swift
//  mtsk
//
//  播放画面：`AVPlayerLayer` 宿主视图 + 画中画 + 手势（UIKit 识别器，单击/双击/拖动/长按互斥更可靠）。
//  系统音量只能经 `MPVolumeView` 的滑块改；它留在视图层级里（几乎透明）还能压住系统音量浮层。
//

import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

/// 手势事件，由播放页决定含义（显隐控件、快进、亮度、音量、临时倍速）。
enum VideoSurfaceGesture {
    enum Axis { case horizontal, vertical }

    case singleTap
    case doubleTap
    /// `location` 是起点在画面宽度里的比例（0…1），左半边调亮度、右半边调音量。
    case panBegan(Axis, location: CGFloat)
    /// 位移占画面尺寸的比例：水平向右为正，垂直向上为正。
    case panChanged(Axis, fraction: CGFloat)
    case panEnded(Axis)
    case longPressBegan
    case longPressEnded
}

/// 画中画与系统音量、屏幕亮度的桥。
@MainActor
final class VideoSurfaceController: NSObject, ObservableObject {
    @Published private(set) var isPictureInPicturePossible = false
    @Published private(set) var isPictureInPictureActive = false

    private var pipController: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    fileprivate weak var volumeSlider: UISlider?

    var isPictureInPictureSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    fileprivate func attach(_ layer: AVPlayerLayer) {
        guard pipController?.playerLayer !== layer, isPictureInPictureSupported,
              let controller = AVPictureInPictureController(playerLayer: layer) else { return }
        controller.delegate = self
        // 回到桌面时自动转画中画（iOS 14.2+）。
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        pipController = controller
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
            let possible = controller.isPictureInPicturePossible
            Task { @MainActor in self?.isPictureInPicturePossible = possible }
        }
    }

    func togglePictureInPicture() {
        guard let pipController else { return }
        if pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        } else {
            pipController.startPictureInPicture()
        }
    }

    var volume: Float {
        get { volumeSlider?.value ?? AVAudioSession.sharedInstance().outputVolume }
        set { volumeSlider?.value = max(0, min(1, newValue)) }
    }

    var brightness: CGFloat {
        get { UIScreen.main.brightness }
        set { UIScreen.main.brightness = max(0, min(1, newValue)) }
    }
}

extension VideoSurfaceController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in self.isPictureInPictureActive = true }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in self.isPictureInPictureActive = false }
    }
}

struct VideoPlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let controller: VideoSurfaceController
    let onGesture: (VideoSurfaceGesture) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlayerHostView {
        let view = PlayerHostView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        view.clipsToBounds = true
        controller.attach(view.playerLayer)

        let volumeView = MPVolumeView(frame: CGRect(x: -200, y: -200, width: 100, height: 40))
        volumeView.alpha = 0.01
        volumeView.isUserInteractionEnabled = false
        view.addSubview(volumeView)
        controller.volumeSlider = volumeView.subviews.compactMap { $0 as? UISlider }.first

        context.coordinator.install(on: view)
        context.coordinator.onGesture = onGesture
        return view
    }

    func updateUIView(_ view: PlayerHostView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        context.coordinator.onGesture = onGesture
    }

    final class PlayerHostView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onGesture: ((VideoSurfaceGesture) -> Void)?
        private var axis: VideoSurfaceGesture.Axis?

        func install(on view: UIView) {
            let double = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
            double.numberOfTapsRequired = 2
            let single = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
            single.require(toFail: double)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            let long = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            long.minimumPressDuration = 0.45
            [double, single, pan, long].forEach(view.addGestureRecognizer)
        }

        @objc private func handleSingleTap() { onGesture?(.singleTap) }
        @objc private func handleDoubleTap() { onGesture?(.doubleTap) }

        @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began: onGesture?(.longPressBegan)
            case .ended, .cancelled, .failed: onGesture?(.longPressEnded)
            default: break
            }
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view, view.bounds.width > 0, view.bounds.height > 0 else { return }
            let translation = recognizer.translation(in: view)
            switch recognizer.state {
            case .began:
                let velocity = recognizer.velocity(in: view)
                let axis: VideoSurfaceGesture.Axis = abs(velocity.x) >= abs(velocity.y) ? .horizontal : .vertical
                self.axis = axis
                let start = recognizer.location(in: view).x - translation.x
                onGesture?(.panBegan(axis, location: start / view.bounds.width))
            case .changed:
                guard let axis else { return }
                let fraction = axis == .horizontal ? translation.x / view.bounds.width : -translation.y / view.bounds.height
                onGesture?(.panChanged(axis, fraction: fraction))
            case .ended, .cancelled, .failed:
                if let axis { onGesture?(.panEnded(axis)) }
                axis = nil
            default:
                break
            }
        }

        /// 从屏幕左边缘起手的水平拖动留给导航的返回手势。
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            let origin = pan.location(in: view.window)
            let velocity = pan.velocity(in: view)
            return !(origin.x < 24 && velocity.x > abs(velocity.y))
        }
    }
}
