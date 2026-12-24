import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import Foundation
import UIKit

/// 自动刷新定位时的画中画回退卡片。
///
/// 当系统不支持 iOS 26+ 的 `BGContinuedProcessingTask`（或提交失败）时启用：
/// 用一个悬浮的画中画小窗把 App 在后台续命，让刷新过程跑完。卡片本身只显示进度，
/// 不需要用户操作。不支持画中画时仍照常跑刷新，只是没有可见进度。
@MainActor
final class LocationRefreshPiP: NSObject {
    static let shared = LocationRefreshPiP()

    private var hostView: SampleBufferHostView?
    private var pipController: AVPictureInPictureController?
    private var possibleObserver: NSKeyValueObservation?
    private var dismissTimer: Timer?

    private var title = "正在刷新定位"
    private var subtitle = "请稍候"
    private var fraction: Double = 0
    private enum Outcome { case running, done, failed }
    private var outcome: Outcome = .running
    private var wantsAutoStart = false

    private override init() { super.init() }

    /// 驱动一次刷新：显示进度卡片，运行 `work`，结束后短暂展示结果再收起。
    func run(
        title: String,
        subtitle: String,
        work: (@escaping (Double, String) -> Void) async -> Bool
    ) async -> Bool {
        start(title: title, subtitle: subtitle)
        let ok = await work { [weak self] frac, sub in
            self?.update(fraction: frac, subtitle: sub)
        }
        finish(success: ok, subtitle: ok ? "定位已刷新" : "刷新未完成")
        return ok
    }

    private func start(title: String, subtitle: String) {
        dismissTimer?.invalidate()
        dismissTimer = nil
        self.title = title
        self.subtitle = subtitle
        self.fraction = 0
        self.outcome = .running
        self.wantsAutoStart = true

        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        configureAudioSession()
        ensureControllerAttached()
        enqueueFrame()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.tryStartPiPIfDesired()
        }
    }

    private func update(fraction: Double, subtitle: String) {
        let clamped = max(0, min(1, fraction))
        if outcome == .running, abs(clamped - self.fraction) < 0.01, subtitle == self.subtitle { return }
        self.fraction = clamped
        self.subtitle = subtitle
        enqueueFrame()
    }

    private func finish(success: Bool, subtitle: String) {
        self.outcome = success ? .done : .failed
        self.fraction = success ? 1 : self.fraction
        self.subtitle = subtitle
        self.wantsAutoStart = false
        enqueueFrame()
        dismissTimer?.invalidate()
        dismissTimer = Timer.scheduledTimer(withTimeInterval: success ? 1.6 : 1.2, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.teardown() }
        }
    }

    private func teardown() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        wantsAutoStart = false
        if let pip = pipController, pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        }
        possibleObserver?.invalidate()
        possibleObserver = nil
        pipController = nil
        hostView?.removeFromSuperview()
        hostView = nil
    }

    // MARK: - 画中画装配

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        if session.category == .playback { return }
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    private func ensureControllerAttached() {
        guard let window = Self.activeKeyWindow() else { return }
        if hostView == nil {
            let view = SampleBufferHostView(frame: CGRect(x: 16, y: 120, width: 300, height: 96))
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            view.alpha = 0.02 // 必须留在窗口层级且非全透明，画中画才认
            window.addSubview(view)
            hostView = view
        } else if hostView?.superview == nil {
            window.addSubview(hostView!)
        }
        guard let displayLayer = hostView?.displayLayer else { return }
        displayLayer.videoGravity = .resizeAspect
        if pipController == nil {
            let source = AVPictureInPictureController.ContentSource(
                sampleBufferDisplayLayer: displayLayer,
                playbackDelegate: self
            )
            let controller = AVPictureInPictureController(contentSource: source)
            controller.delegate = self
            controller.canStartPictureInPictureAutomaticallyFromInline = true
            controller.requiresLinearPlayback = true
            possibleObserver = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] ctrl, _ in
                let possible = ctrl.isPictureInPicturePossible
                Task { @MainActor in
                    if possible { self?.tryStartPiPIfDesired() }
                }
            }
            pipController = controller
        }
    }

    private func tryStartPiPIfDesired() {
        guard wantsAutoStart, let pip = pipController else { return }
        if !pip.isPictureInPictureActive && pip.isPictureInPicturePossible {
            pip.startPictureInPicture()
        }
    }

    private func enqueueFrame() {
        guard let displayLayer = hostView?.displayLayer else { return }
        let renderer = displayLayer.sampleBufferRenderer
        renderer.flush()
        guard let buffer = renderSampleBuffer() else { return }
        renderer.enqueue(buffer)
    }

    private func renderSampleBuffer() -> CMSampleBuffer? {
        let width = 600, height = 192
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ]
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                  attrs as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
              let pb = pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: colorSpace,
                                  bitmapInfo: bitmapInfo) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        drawCard(in: CGRect(x: 0, y: 0, width: width, height: height))
        UIGraphicsPopContext()

        var formatDesc: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb,
                                                           formatDescriptionOut: &formatDesc) == noErr,
              let format = formatDesc else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 1),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb,
                                                       formatDescription: format, sampleTiming: &timing,
                                                       sampleBufferOut: &sampleBuffer) == noErr,
              let sb = sampleBuffer else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_DisplayImmediately] = kCFBooleanTrue
        }
        return sb
    }

    /// 扁平进度卡：深色底、顶部标题、细进度条、底部说明。不用渐变。
    private func drawCard(in rect: CGRect) {
        let accent: UIColor
        switch outcome {
        case .running: accent = UIColor(red: 0.30, green: 0.56, blue: 1.0, alpha: 1)
        case .done: accent = UIColor(red: 0.16, green: 0.82, blue: 0.54, alpha: 1)
        case .failed: accent = UIColor(red: 0.96, green: 0.40, blue: 0.40, alpha: 1)
        }
        UIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1).setFill()
        UIRectFill(rect)

        // 圆点 + 标题
        accent.setFill()
        UIBezierPath(ovalIn: CGRect(x: 28, y: 32, width: 12, height: 12)).fill()
        (title as NSString).draw(
            at: CGPoint(x: 50, y: 24),
            withAttributes: [
                .font: UIFont.systemFont(ofSize: 28, weight: .semibold),
                .foregroundColor: UIColor.white,
            ]
        )

        // 进度条
        let trackRect = CGRect(x: 28, y: 92, width: rect.width - 56, height: 10)
        UIColor.white.withAlphaComponent(0.14).setFill()
        UIBezierPath(roundedRect: trackRect, cornerRadius: 5).fill()
        let filledWidth = max(10, trackRect.width * CGFloat(fraction))
        accent.setFill()
        UIBezierPath(roundedRect: CGRect(x: trackRect.minX, y: trackRect.minY, width: filledWidth, height: 10), cornerRadius: 5).fill()

        // 说明
        (subtitle as NSString).draw(
            at: CGPoint(x: 28, y: 124),
            withAttributes: [
                .font: UIFont.systemFont(ofSize: 22, weight: .medium),
                .foregroundColor: UIColor.white.withAlphaComponent(0.78),
            ]
        )
    }

    private static func activeKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first
    }
}

extension LocationRefreshPiP: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {}
}

extension LocationRefreshPiP: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        Task { @MainActor in self.enqueueFrame() }
    }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion: @escaping () -> Void) {
        completion()
    }
}

private final class SampleBufferHostView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}
