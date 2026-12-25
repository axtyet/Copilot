import AVFoundation
import Photos
import PhotosUI
import SwiftUI
import UIKit

public final class LiveVideoContainerView: UIView {
    public override class var layerClass: AnyClass { AVPlayerLayer.self }

    public var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }
}

public struct LiveVideoPlayerView: UIViewRepresentable {
    public let videoURL: URL
    public let playTrigger: Int
    public let isLooping: Bool
    public let isMuted: Bool
    public var videoGravity: AVLayerVideoGravity = .resizeAspect
    public let onReadyToDisplay: (() -> Void)?
    public let onPlaybackEnded: (() -> Void)?

    public init(
        videoURL: URL,
        playTrigger: Int,
        isLooping: Bool,
        isMuted: Bool = false,
        videoGravity: AVLayerVideoGravity = .resizeAspect,
        onReadyToDisplay: (() -> Void)? = nil,
        onPlaybackEnded: (() -> Void)? = nil
    ) {
        self.videoURL = videoURL
        self.playTrigger = playTrigger
        self.isLooping = isLooping
        self.isMuted = isMuted
        self.videoGravity = videoGravity
        self.onReadyToDisplay = onReadyToDisplay
        self.onPlaybackEnded = onPlaybackEnded
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onReadyToDisplay: onReadyToDisplay, onPlaybackEnded: onPlaybackEnded)
    }

    public func makeUIView(context: Context) -> LiveVideoContainerView {
        let view = LiveVideoContainerView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.playerLayer.videoGravity = videoGravity
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        return view
    }

    public func updateUIView(_ uiView: LiveVideoContainerView, context: Context) {
        uiView.playerLayer.videoGravity = videoGravity
        context.coordinator.onReadyToDisplay = onReadyToDisplay
        context.coordinator.onPlaybackEnded = onPlaybackEnded
        context.coordinator.isLooping = isLooping

        if context.coordinator.loadedURL != videoURL {
            context.coordinator.load(url: videoURL, onto: uiView.playerLayer)
        }
        context.coordinator.player?.isMuted = isMuted

        if context.coordinator.lastPlayTrigger != playTrigger {
            context.coordinator.lastPlayTrigger = playTrigger
            context.coordinator.restart()
        } else if isLooping && !context.coordinator.wasLooping {
            context.coordinator.restart()
        }
        context.coordinator.wasLooping = isLooping
    }

    public static func dismantleUIView(_ uiView: LiveVideoContainerView, coordinator: Coordinator) {
        coordinator.teardown(layer: uiView.playerLayer)
    }

    @MainActor
    public final class Coordinator: NSObject {
        var player: AVPlayer?
        var loadedURL: URL?
        var lastPlayTrigger: Int = -1
        var isLooping = false
        var wasLooping = false
        var onReadyToDisplay: (() -> Void)?
        var onPlaybackEnded: (() -> Void)?
        private var endObserver: NSObjectProtocol?
        private var readyObservation: NSKeyValueObservation?

        init(onReadyToDisplay: (() -> Void)?, onPlaybackEnded: (() -> Void)?) {
            self.onReadyToDisplay = onReadyToDisplay
            self.onPlaybackEnded = onPlaybackEnded
        }

        func load(url: URL, onto layer: AVPlayerLayer) {
            teardown(layer: layer)
            loadedURL = url
            let item = AVPlayerItem(url: url)
            let newPlayer = AVPlayer(playerItem: item)
            newPlayer.actionAtItemEnd = .none
            layer.player = newPlayer
            player = newPlayer

            readyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] observedLayer, _ in
                if observedLayer.isReadyForDisplay {
                    Task { @MainActor [weak self] in
                        self?.onReadyToDisplay?()
                    }
                }
            }

            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.isLooping {
                        self.player?.seek(to: .zero)
                        self.player?.play()
                    } else {
                        self.onPlaybackEnded?()
                    }
                }
            }
        }

        func restart() {
            guard let player else { return }
            player.seek(to: .zero) { _ in
                Task { @MainActor in
                    player.play()
                }
            }
        }

        func teardown(layer: AVPlayerLayer) {
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
            readyObservation?.invalidate()
            readyObservation = nil
            player?.pause()
            layer.player = nil
            player = nil
            loadedURL = nil
        }
    }
}

public struct LivePhotoRepresentable: UIViewRepresentable {
    public let livePhoto: PHLivePhoto
    public let autoPlayTrigger: Int
    public let isLooping: Bool

    public init(livePhoto: PHLivePhoto, autoPlayTrigger: Int, isLooping: Bool) {
        self.livePhoto = livePhoto
        self.autoPlayTrigger = autoPlayTrigger
        self.isLooping = isLooping
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeUIView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = .scaleAspectFit
        view.backgroundColor = .clear
        view.clipsToBounds = false
        view.delegate = context.coordinator
        return view
    }

    public func updateUIView(_ uiView: PHLivePhotoView, context: Context) {
        context.coordinator.isLooping = isLooping
        if uiView.livePhoto !== livePhoto {
            uiView.livePhoto = livePhoto
        }
        if context.coordinator.lastTrigger != autoPlayTrigger {
            context.coordinator.lastTrigger = autoPlayTrigger
            uiView.startPlayback(with: .full)
        }
        if isLooping && !context.coordinator.wasLooping {
            uiView.startPlayback(with: .full)
        } else if !isLooping && context.coordinator.wasLooping {
            uiView.stopPlayback()
        }
        context.coordinator.wasLooping = isLooping
    }

    @MainActor
    public final class Coordinator: NSObject, PHLivePhotoViewDelegate {
        var lastTrigger: Int = -1
        var isLooping = false
        var wasLooping = false

        public func livePhotoView(_ livePhotoView: PHLivePhotoView, didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            if isLooping {
                livePhotoView.startPlayback(with: .full)
            }
        }
    }
}

public final class ZoomContainerScrollView: UIScrollView {
    weak var zoomContentView: UIView?
    weak var zoomedImageView: UIImageView?
    weak var liveVideoView: LiveVideoContainerView?

    public override func layoutSubviews() {
        super.layoutSubviews()
        if zoomScale <= 1.001, let zoomContentView {
            zoomContentView.frame = bounds
            zoomedImageView?.frame = zoomContentView.bounds
            liveVideoView?.frame = zoomContentView.bounds
            contentSize = bounds.size
        }
    }
}

public struct ZoomableImageScrollView: UIViewRepresentable {
    public let image: UIImage?
    public var animatedGIFData: Data? = nil
    public var preferHDR: Bool = false
    public var liveVideoURL: URL? = nil
    public var showLiveVideo: Bool = false
    public var livePlayTrigger: Int = 0
    public var isLoopingLivePhoto: Bool = false
    public let onSingleTap: () -> Void
    public var onLiveReadyToDisplay: (() -> Void)? = nil
    public var onLivePlaybackEnded: (() -> Void)? = nil

    public init(
        image: UIImage?,
        animatedGIFData: Data? = nil,
        preferHDR: Bool = false,
        liveVideoURL: URL? = nil,
        showLiveVideo: Bool = false,
        livePlayTrigger: Int = 0,
        isLoopingLivePhoto: Bool = false,
        onSingleTap: @escaping () -> Void,
        onLiveReadyToDisplay: (() -> Void)? = nil,
        onLivePlaybackEnded: (() -> Void)? = nil
    ) {
        self.image = image
        self.animatedGIFData = animatedGIFData
        self.preferHDR = preferHDR
        self.liveVideoURL = liveVideoURL
        self.showLiveVideo = showLiveVideo
        self.livePlayTrigger = livePlayTrigger
        self.isLoopingLivePhoto = isLoopingLivePhoto
        self.onSingleTap = onSingleTap
        self.onLiveReadyToDisplay = onLiveReadyToDisplay
        self.onLivePlaybackEnded = onLivePlaybackEnded
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            onSingleTap: onSingleTap,
            onLiveReadyToDisplay: onLiveReadyToDisplay,
            onLivePlaybackEnded: onLivePlaybackEnded
        )
    }

    public func makeUIView(context: Context) -> ZoomContainerScrollView {
        let scroll = ZoomContainerScrollView()
        scroll.backgroundColor = .clear
        scroll.minimumZoomScale = 1.0
        scroll.maximumZoomScale = 6.0
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.bouncesZoom = true
        scroll.isScrollEnabled = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = context.coordinator

        let contentView = UIView(frame: scroll.bounds)
        contentView.backgroundColor = .clear
        scroll.addSubview(contentView)

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.preferredImageDynamicRange = preferHDR ? .high : .standard
        imageView.frame = contentView.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(imageView)

        let liveView = LiveVideoContainerView(frame: contentView.bounds)
        liveView.backgroundColor = .clear
        liveView.isUserInteractionEnabled = false
        liveView.playerLayer.videoGravity = .resizeAspect
        liveView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        liveView.alpha = 0
        liveView.isHidden = true
        contentView.addSubview(liveView)

        scroll.zoomContentView = contentView
        scroll.zoomedImageView = imageView
        scroll.liveVideoView = liveView
        context.coordinator.zoomContentView = contentView
        context.coordinator.imageView = imageView
        context.coordinator.liveVideoView = liveView
        context.coordinator.scrollView = scroll

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scroll.addGestureRecognizer(singleTap)

        return scroll
    }

    public func updateUIView(_ uiView: ZoomContainerScrollView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.onLiveReadyToDisplay = onLiveReadyToDisplay
        context.coordinator.onLivePlaybackEnded = onLivePlaybackEnded
        context.coordinator.imageView?.preferredImageDynamicRange = preferHDR ? .high : .standard

        if let animatedGIFData {
            context.coordinator.hideAndResetLiveVideo(teardownPlayer: true)
            let currentHash = animatedGIFData.hashValue
            if context.coordinator.lastGIFDataHash != currentHash {
                context.coordinator.lastGIFDataHash = currentHash
                if context.coordinator.imageView?.image == nil, let image {
                    context.coordinator.imageView?.image = image
                }
                let coordinator = context.coordinator
                coordinator.decodeTask?.cancel()
                let rawData = animatedGIFData
                coordinator.decodeTask = Task {
                    let decoded = await Task.detached(priority: .userInitiated) {
                        AnimatedGIFView.decodeAnimatedGIF(from: rawData, maxPixelSize: 1400) ?? UIImage(data: rawData)
                    }.value
                    guard !Task.isCancelled,
                          let decoded,
                          coordinator.lastGIFDataHash == currentHash,
                          let imageView = coordinator.imageView,
                          let scrollView = coordinator.scrollView else { return }
                    let wasAtRestScale = abs(scrollView.zoomScale - scrollView.minimumZoomScale) < 0.01
                    imageView.image = decoded
                    if wasAtRestScale {
                        scrollView.zoomScale = scrollView.minimumZoomScale
                        scrollView.isScrollEnabled = false
                    }
                    scrollView.setNeedsLayout()
                }
            }
            return
        }

        context.coordinator.decodeTask?.cancel()
        context.coordinator.decodeTask = nil
        context.coordinator.lastGIFDataHash = 0
        if context.coordinator.imageView?.image !== image {
            let wasAtRestScale = abs(uiView.zoomScale - uiView.minimumZoomScale) < 0.01
            context.coordinator.imageView?.image = image
            if wasAtRestScale {
                uiView.zoomScale = uiView.minimumZoomScale
                uiView.isScrollEnabled = false
            }
            uiView.setNeedsLayout()
        }

        context.coordinator.syncLiveVideo(
            url: liveVideoURL,
            show: showLiveVideo,
            playTrigger: livePlayTrigger,
            isLooping: isLoopingLivePhoto
        )
    }

    public static func dismantleUIView(_ uiView: ZoomContainerScrollView, coordinator: Coordinator) {
        coordinator.decodeTask?.cancel()
        coordinator.decodeTask = nil
        coordinator.lastGIFDataHash = 0
        coordinator.hideAndResetLiveVideo(teardownPlayer: true)
        coordinator.imageView?.image = nil
    }

    @MainActor
    public final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var zoomContentView: UIView?
        weak var imageView: UIImageView?
        weak var liveVideoView: LiveVideoContainerView?
        weak var scrollView: ZoomContainerScrollView?
        var onSingleTap: () -> Void
        var onLiveReadyToDisplay: (() -> Void)?
        var onLivePlaybackEnded: (() -> Void)?
        var lastGIFDataHash: Int = 0
        var decodeTask: Task<Void, Never>?

        private var livePlayer: AVPlayer?
        private var loadedLiveURL: URL?
        private var lastLivePlayTrigger: Int = -1
        private var isLoopingLive = false
        private var wasLoopingLive = false
        private var isShowingLive = false
        private var endObserver: NSObjectProtocol?
        private var readyObservation: NSKeyValueObservation?

        init(
            onSingleTap: @escaping () -> Void,
            onLiveReadyToDisplay: (() -> Void)?,
            onLivePlaybackEnded: (() -> Void)?
        ) {
            self.onSingleTap = onSingleTap
            self.onLiveReadyToDisplay = onLiveReadyToDisplay
            self.onLivePlaybackEnded = onLivePlaybackEnded
        }

        func syncLiveVideo(url: URL?, show: Bool, playTrigger: Int, isLooping: Bool) {
            isLoopingLive = isLooping
            guard let liveView = liveVideoView else { return }
            guard let url, show else {
                hideAndResetLiveVideo(teardownPlayer: url == nil)
                wasLoopingLive = isLooping
                return
            }

            try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
            let wasShowing = isShowingLive
            isShowingLive = true
            liveView.isHidden = false

            if loadedLiveURL != url {
                loadLive(url: url, onto: liveView.playerLayer)
            }
            livePlayer?.isMuted = false

            if lastLivePlayTrigger != playTrigger || !wasShowing || (isLooping && !wasLoopingLive) {
                lastLivePlayTrigger = playTrigger
                restartLive()
            }
            wasLoopingLive = isLooping
        }

        private func loadLive(url: URL, onto layer: AVPlayerLayer) {
            teardownLive(layer: layer)
            loadedLiveURL = url
            liveVideoView?.alpha = 0

            let item = AVPlayerItem(url: url)
            let newPlayer = AVPlayer(playerItem: item)
            newPlayer.actionAtItemEnd = .none
            layer.player = newPlayer
            livePlayer = newPlayer

            readyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] observedLayer, _ in
                if observedLayer.isReadyForDisplay {
                    Task { @MainActor [weak self] in
                        self?.revealLiveVideoIfNeeded()
                    }
                }
            }

            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isShowingLive else { return }
                    if self.isLoopingLive {
                        self.livePlayer?.seek(to: .zero)
                        self.livePlayer?.play()
                    } else {
                        UIView.animate(withDuration: 0.25, animations: {
                            self.liveVideoView?.alpha = 0
                        }, completion: { _ in
                            if !self.isShowingLive {
                                self.liveVideoView?.isHidden = true
                            }
                        })
                        self.isShowingLive = false
                        self.onLivePlaybackEnded?()
                    }
                }
            }
        }

        private func restartLive() {
            guard let livePlayer else { return }
            livePlayer.seek(to: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isShowingLive else { return }
                    self.livePlayer?.play()
                    if self.liveVideoView?.playerLayer.isReadyForDisplay == true {
                        self.revealLiveVideoIfNeeded()
                    }
                }
            }
        }

        private func revealLiveVideoIfNeeded() {
            guard isShowingLive, let liveView = liveVideoView else { return }
            liveView.isHidden = false
            if liveView.alpha < 0.99 {
                UIView.animate(withDuration: 0.16) {
                    liveView.alpha = 1
                }
            }
            onLiveReadyToDisplay?()
        }

        func hideAndResetLiveVideo(teardownPlayer: Bool) {
            isShowingLive = false
            livePlayer?.pause()
            liveVideoView?.layer.removeAllAnimations()
            liveVideoView?.alpha = 0
            liveVideoView?.isHidden = true
            if teardownPlayer, let layer = liveVideoView?.playerLayer {
                teardownLive(layer: layer)
            }
        }

        private func teardownLive(layer: AVPlayerLayer) {
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
            readyObservation?.invalidate()
            readyObservation = nil
            livePlayer?.pause()
            layer.player = nil
            livePlayer = nil
            loadedLiveURL = nil
        }

        public func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            zoomContentView
        }

        public func scrollViewDidZoom(_ scrollView: UIScrollView) {
            scrollView.isScrollEnabled = scrollView.zoomScale > 1.01
        }

        @objc func handleSingleTap() {
            onSingleTap()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = gesture.location(in: zoomContentView ?? imageView)
                let size = CGSize(width: scrollView.bounds.width / 2.5, height: scrollView.bounds.height / 2.5)
                let origin = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
                scrollView.zoom(to: CGRect(origin: origin, size: size), animated: true)
            }
        }
    }
}
