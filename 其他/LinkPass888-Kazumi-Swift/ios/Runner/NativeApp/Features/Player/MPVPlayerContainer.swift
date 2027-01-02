import Foundation
import SwiftUI
import UIKit

// MARK: - 画面

final class MPVHostView: UIView, UIPointerInteractionDelegate {
    let metalView = MPVMetalView()
    let overlay = DanmakuOverlayView()
    weak var engine: MPVEngine?

    private var videoSize: CGSize = .zero
    private var lastLayoutSize: CGSize = .zero
    private var fillMode: MPVPlayerContainer.MPVFillMode = .fit
    private var danmakuTopInset: CGFloat = 0
    private var hidesPointer = false
    private lazy var pointerInteraction = UIPointerInteraction(delegate: self)

    private var overlayLeading: NSLayoutConstraint!
    private var overlayTop: NSLayoutConstraint!
    private var overlayWidth: NSLayoutConstraint!
    private var overlayHeight: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        addInteraction(pointerInteraction)
        metalView.translatesAutoresizingMaskIntoConstraints = false
        overlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(metalView)
        addSubview(overlay)
        overlayLeading = overlay.leadingAnchor.constraint(equalTo: leadingAnchor)
        overlayTop = overlay.topAnchor.constraint(equalTo: topAnchor)
        overlayWidth = overlay.widthAnchor.constraint(equalToConstant: 0)
        overlayHeight = overlay.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            metalView.leadingAnchor.constraint(equalTo: leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: trailingAnchor),
            metalView.topAnchor.constraint(equalTo: topAnchor),
            metalView.bottomAnchor.constraint(equalTo: bottomAnchor),
            overlayLeading,
            overlayTop,
            overlayWidth,
            overlayHeight,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            engine?.requestRender()
        }
    }

    // MARK: - 按钮进出全屏钉住目标尺寸

    private var pinTargetBoundsSize: CGSize?
    private var pinSettleTask: Task<Void, Never>?
    private var pinSawLayoutChange = false
    private var pinGraceRearmed = false
    private var pinMismatchRearms = 0

    static func pinnedDrawableSize(for targetBoundsSize: CGSize, displayScale: CGFloat) -> CGSize {
        let scale = displayScale > 0 ? displayScale : 1
        return CGSize(
            width: targetBoundsSize.width * scale,
            height: targetBoundsSize.height * scale
        )
    }

    /// 按钮进出全屏点下去那一刻调用：按目标尺寸钉住 drawable，
    /// 翻态后 bounds 一步落到目标尺寸、位置一步对。
    ///
    /// 以前 MPVKit 的 MoltenVK 上下文只在建 VO 时读一次 drawableSize，
    /// 尺寸变了不会跟上，只能切 options/vo 强制销毁重建视频输出（一次进出要建两次，
    /// 大屏上还要靠手动触发重建才不突变）。现在 MoltenVK 上下文补上了
    /// VOCTRL_CHECK_EVENTS / VO_EVENT_RESIZE：这里写入新 drawableSize 后，
    /// MPVMetalLayer 发出尺寸变化通知，VO 线程原生重配 swapchain 与视口，
    /// 不再销毁重建 VO，也不会重载片源。
    func beginTransition(to targetBoundsSize: CGSize) {
        guard targetBoundsSize.width > 1, targetBoundsSize.height > 1 else { return }
        let scale = metalView.traitCollection.displayScale
        let pinnedDrawableSize = Self.pinnedDrawableSize(
            for: targetBoundsSize,
            displayScale: scale
        )
        pinTargetBoundsSize = targetBoundsSize
        pinSawLayoutChange = false
        pinGraceRearmed = false
        pinMismatchRearms = 0
        metalView.pinnedDrawableSize = pinnedDrawableSize
        metalView.updateDrawableSize()
        armPinSettleTimer(after: .milliseconds(100))
    }

    private func armPinSettleTimer(after delay: Duration) {
        pinSettleTask?.cancel()
        pinSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.pinSettleTask = nil
            self.settlePin()
        }
    }

    private func settlePin() {
        guard let target = pinTargetBoundsSize else { return }
        if !pinSawLayoutChange, !pinGraceRearmed {
            pinGraceRearmed = true
            armPinSettleTimer(after: .milliseconds(250))
            return
        }
        let settled = bounds.size
        let matchesTarget = abs(settled.width - target.width) <= 1
            && abs(settled.height - target.height) <= 1
        if !matchesTarget, pinMismatchRearms < 4 {
            pinMismatchRearms += 1
            armPinSettleTimer(after: .milliseconds(150))
            return
        }
        pinTargetBoundsSize = nil
        metalView.pinnedDrawableSize = nil
        // 解钉后 drawable 跟回实际 bounds：尺寸没变（matchesTarget）时
        // 写入被去重、不会重复通知；对不上时这次写入触发原生重配，
        // 把画面纠到实际尺寸。
        metalView.updateDrawableSize()
    }

    func cancelTransition() {
        guard pinTargetBoundsSize != nil else { return }
        pinSettleTask?.cancel()
        pinSettleTask = nil
        pinTargetBoundsSize = nil
        metalView.pinnedDrawableSize = nil
        metalView.updateDrawableSize()
    }

    func updateVideoLayout(
        videoSize: CGSize,
        fillMode: MPVPlayerContainer.MPVFillMode,
        danmakuTopInset: CGFloat
    ) {
        let geometryChanged = videoSize != self.videoSize || fillMode != self.fillMode
        let insetChanged = danmakuTopInset != self.danmakuTopInset
        guard geometryChanged || insetChanged else { return }
        self.videoSize = videoSize
        self.fillMode = fillMode
        self.danmakuTopInset = danmakuTopInset
        setNeedsLayout()
        if geometryChanged {
            metalView.setNeedsLayout()
            metalView.updateDrawableSize()
        }
    }

    func updatePointerHidden(_ hidden: Bool) {
        guard hidden != hidesPointer else { return }
        hidesPointer = hidden
        pointerInteraction.invalidate()
    }

    func pointerInteraction(
        _ interaction: UIPointerInteraction,
        styleFor region: UIPointerRegion
    ) -> UIPointerStyle? {
        hidesPointer ? .hidden() : nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastLayoutSize {
            lastLayoutSize = bounds.size
            metalView.setNeedsLayout()
            metalView.updateDrawableSize()
            if pinTargetBoundsSize != nil {
                pinSawLayoutChange = true
                armPinSettleTimer(after: .milliseconds(100))
            }
        }
        let rect = fillMode.videoRect(in: bounds, videoSize: videoSize)
        let inset = max(0, danmakuTopInset - rect.minY)
        let top = rect.minY + inset
        let height = max(0, rect.height * 0.8 - inset)
        if overlayLeading.constant != rect.minX { overlayLeading.constant = rect.minX }
        if overlayTop.constant != top { overlayTop.constant = top }
        if overlayWidth.constant != rect.width { overlayWidth.constant = rect.width }
        if overlayHeight.constant != height { overlayHeight.constant = height }
    }
}

// MARK: - SwiftUI 容器

struct MPVPlayerContainer: UIViewRepresentable {
    let url: URL
    let referer: String?
    let userAgent: String?
    let cookie: String?
    let proxyURL: String?
    let shaderPaths: [String]
    let fillMode: MPVFillMode
    let videoAspectOverride: String
    let danmaku: [DanmakuComment]
    let danmakuStyle: DanmakuOverlayView.Style
    let danmakuPlaybackRate: Double
    let danmakuTopInset: CGFloat
    var hidesPointer: Bool = false
    let lowMemoryMode: LowMemoryMode
    let hardwareDecodeEnabled: Bool
    let hardwareDecodeMode: HardwareDecodeMode
    var backgroundAutoPiP: Bool = false
    let surface: PlayerSurfaceModel

    private func cacheSizeForPolicy() -> Int {
        PlaybackCachePolicy.bytes(
            mode: lowMemoryMode,
            isMetered: MeteredNetworkMonitor.shared.isMetered,
            isLocalPlayback: url.isFileURL
        )
    }

    enum MPVFillMode {
        case fit
        case crop
        case stretch
    }

    private var videoSizeForLayout: CGSize {
        videoAspectOverride == "4:3" ? CGSize(width: 4, height: 3) : surface.videoSize
    }

    func makeUIView(context: Context) -> MPVHostView {
        let host = MPVHostView()
        let engine = MPVEngine()
        engine.applyCacheSize(cacheSizeForPolicy())
        engine.hardwareDecodeEnabled = hardwareDecodeEnabled
        engine.hardwareDecodeMode = hardwareDecodeMode
        engine.backgroundAutoPiPEnabled = backgroundAutoPiP
        context.coordinator.lowMemoryMode = lowMemoryMode
        context.coordinator.isLocalPlayback = url.isFileURL
        context.coordinator.meteredNetworkObserverToken = MeteredNetworkObserverHub.register { [weak engine, weak coordinator = context.coordinator] in
            guard let engine, let coordinator else { return false }
            engine.applyCacheSize(
                PlaybackCachePolicy.bytes(
                    mode: coordinator.lowMemoryMode,
                    isMetered: MeteredNetworkMonitor.shared.isMetered,
                    isLocalPlayback: coordinator.isLocalPlayback
                )
            )
            return true
        }
        engine.onSnapshot = { [weak surface] snapshot in
            surface?.handle(snapshot: snapshot)
        }
        engine.onLog = { message in
            KazumiLogBuffer.player("mpv: \(message)")
        }
        engine.onFirstFrame = { [weak surface] in
            surface?.hasFirstFrame = true
        }
        surface.onRecoverFromStall = { [weak engine, weak surface] time in
            guard let surface, surface.wantsPlaying, let engine else { return false }
            guard engine.recoverFromStall(at: time) else { return false }
            surface.prepareForPlaybackRestart()
            return true
        }
        surface.onBeginPinnedTransition = { [weak host] targetBoundsSize in
            host?.beginTransition(to: targetBoundsSize)
        }
        surface.onCancelFullscreenTransition = { [weak host] in
            host?.cancelTransition()
        }
        engine.start(in: host.metalView)
        host.engine = engine

        context.coordinator.engine = engine
        context.coordinator.surface = surface
        context.coordinator.overlay = host.overlay
        surface.attach(engine: engine)
        surface.danmakuOverlay = host.overlay
        host.overlay.clock = surface
        host.updateVideoLayout(
            videoSize: videoSizeForLayout,
            fillMode: fillMode,
            danmakuTopInset: danmakuTopInset
        )
        host.updatePointerHidden(hidesPointer)
        context.coordinator.apply(
            url: url,
            referer: referer,
            userAgent: userAgent,
            cookie: cookie,
            shaders: shaderPaths,
            fill: fillMode,
            videoAspectOverride: videoAspectOverride,
            proxyURL: proxyURL
        )
        return host
    }

    func updateUIView(_ uiView: MPVHostView, context: Context) {
        context.coordinator.surface = surface
        context.coordinator.lowMemoryMode = lowMemoryMode
        context.coordinator.isLocalPlayback = url.isFileURL
        surface.attach(engine: context.coordinator.engine)
        context.coordinator.engine?.applyCacheSize(cacheSizeForPolicy())
        uiView.updateVideoLayout(
            videoSize: videoSizeForLayout,
            fillMode: fillMode,
            danmakuTopInset: danmakuTopInset
        )
        uiView.updatePointerHidden(hidesPointer)
        context.coordinator.apply(
            url: url,
            referer: referer,
            userAgent: userAgent,
            cookie: cookie,
            shaders: shaderPaths,
            fill: fillMode,
            videoAspectOverride: videoAspectOverride,
            proxyURL: proxyURL
        )
        context.coordinator.overlay?.apply(
            comments: danmaku,
            style: danmakuStyle,
            playbackRate: danmakuPlaybackRate
        )
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleUIView(_ uiView: MPVHostView, coordinator: Coordinator) {
        coordinator.overlay?.clock = nil
        coordinator.overlay = nil
        uiView.overlay.clock = nil
        coordinator.surface?.detach(engine: coordinator.engine)
        if coordinator.engine != nil {
            KazumiLogBuffer.player("mpv: 内核已销毁")
        }
        coordinator.engine?.stop()
        coordinator.engine = nil
        if let token = coordinator.meteredNetworkObserverToken {
            MeteredNetworkObserverHub.unregister(token)
            coordinator.meteredNetworkObserverToken = nil
        }
    }

    @MainActor
    private enum MeteredNetworkObserverHub {
        private static var observers: [UUID: () -> Bool] = [:]

        static func register(_ handler: @escaping () -> Bool) -> UUID {
            let token = UUID()
            observers[token] = handler
            syncMonitorHandler()
            return token
        }

        static func unregister(_ token: UUID) {
            observers.removeValue(forKey: token)
            syncMonitorHandler()
        }

        private static func syncMonitorHandler() {
            if observers.isEmpty {
                MeteredNetworkMonitor.shared.onChange = nil
            } else if MeteredNetworkMonitor.shared.onChange == nil {
                MeteredNetworkMonitor.shared.onChange = {
                    let tokens = Array(observers.keys)
                    for token in tokens {
                        guard let handler = observers[token] else { continue }
                        if !handler() {
                            observers.removeValue(forKey: token)
                        }
                    }
                    if observers.isEmpty {
                        MeteredNetworkMonitor.shared.onChange = nil
                    }
                }
            }
        }
    }

    @MainActor
    final class Coordinator {
        weak var surface: PlayerSurfaceModel?
        weak var overlay: DanmakuOverlayView?
        var engine: MPVEngine?
        var meteredNetworkObserverToken: UUID?
        var lowMemoryMode: LowMemoryMode = .auto
        var isLocalPlayback = false

        private var lastRequest: MPVPlaybackRequest?
        private var lastLoadedURL: URL?
        private var lastShaders: [String] = []
        private var lastFill: MPVFillMode?
        private var lastVideoAspectOverride = ""
        private var lastProxy: String?

        func apply(
            url: URL,
            referer: String?,
            userAgent: String?,
            cookie: String?,
            shaders: [String],
            fill: MPVFillMode,
            videoAspectOverride: String,
            proxyURL: String?
        ) {
            guard let engine else { return }
            if shaders != lastShaders {
                lastShaders = shaders
                engine.setShaders(shaders)
            }
            if fill != lastFill {
                lastFill = fill
                switch fill {
                case .fit:
                    engine.setOptionForPlayback("panscan", "0")
                    engine.setOptionForPlayback("keepaspect", "yes")
                case .crop:
                    engine.setOptionForPlayback("panscan", "1.0")
                    engine.setOptionForPlayback("keepaspect", "yes")
                case .stretch:
                    engine.setOptionForPlayback("panscan", "0")
                    engine.setOptionForPlayback("keepaspect", "no")
                }
            }
            if videoAspectOverride != lastVideoAspectOverride {
                lastVideoAspectOverride = videoAspectOverride
                engine.setOptionForPlayback("video-aspect-override", videoAspectOverride)
            }
            if proxyURL != lastProxy {
                lastProxy = proxyURL
                engine.setProxy(proxyURL)
            }
            let request = MPVPlaybackRequest(
                url: url,
                referer: referer,
                userAgent: userAgent,
                cookie: cookie
            )
            switch request.change(from: lastRequest) {
            case .unchanged:
                return
            case .headersOnly:
                guard lastLoadedURL == url, engine.hasLoadedSource else {
                    lastRequest = request
                    lastLoadedURL = url
                    surface?.markWantsPlaying()
                    engine.load(request)
                    return
                }
                lastRequest = request
                engine.updatePlaybackRequest(request)
                KazumiLogBuffer.player("播放请求头已刷新（同一地址，不重开）")
            case .urlChanged:
                lastRequest = request
                lastLoadedURL = url
                surface?.markWantsPlaying()
                engine.load(request)
            }
        }
    }
}

extension MPVPlayerContainer.MPVFillMode {
    func videoRect(in bounds: CGRect, videoSize: CGSize) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0,
              bounds.width > 0, bounds.height > 0
        else { return bounds }

        let scaleX = bounds.width / videoSize.width
        let scaleY = bounds.height / videoSize.height
        let scale: CGFloat
        switch self {
        case .stretch:
            return bounds
        case .fit:
            scale = min(scaleX, scaleY)
        case .crop:
            scale = max(scaleX, scaleY)
        }
        let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        let rect = CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        let visible = rect.intersection(bounds)
        return visible.isNull || visible.isEmpty ? bounds : visible
    }
}
