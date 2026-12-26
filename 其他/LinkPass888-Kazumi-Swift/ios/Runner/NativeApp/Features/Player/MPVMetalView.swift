import Metal
import QuartzCore
import UIKit

final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            guard newValue.width > 1, newValue.height > 1 else { return }
            if Thread.isMainThread {
                super.drawableSize = newValue
            } else {
                let scale = contentsScale > 0 ? contentsScale : 1
                let expectedSize = CGSize(
                    width: max(1, bounds.width * scale),
                    height: max(1, bounds.height * scale)
                )
                guard bounds.width <= 1 || bounds.height <= 1 || newValue == expectedSize else {
                    return
                }
                performSelector(
                    onMainThread: #selector(applyDrawableSize(_:)),
                    with: Self.boxSize(newValue),
                    waitUntilDone: false
                )
            }
        }
    }

    @objc private func applyDrawableSize(_ value: NSValue) {
        let size = value.cgSizeValue
        let scale = contentsScale > 0 ? contentsScale : 1
        let expectedSize = CGSize(
            width: max(1, bounds.width * scale),
            height: max(1, bounds.height * scale)
        )
        guard bounds.width <= 1 || bounds.height <= 1 || size == expectedSize else {
            return
        }
        super.drawableSize = size
    }

    private static func boxSize(_ size: CGSize) -> NSValue {
        NSValue(cgSize: size)
    }
}

final class MPVMetalView: UIView {
    private let videoLayer = MPVMetalLayer()

    var metalLayer: MPVMetalLayer { videoLayer }

    var pinnedDrawableSize: CGSize?

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureMetalLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureMetalLayer()
    }

    private func configureMetalLayer() {
        backgroundColor = .black
        isOpaque = true

        videoLayer.delegate = nil
        layer.addSublayer(videoLayer)
        videoLayer.frame = bounds
        videoLayer.device = MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.wantsExtendedDynamicRangeContent = false
        metalLayer.contentsGravity = .resizeAspect
        metalLayer.masksToBounds = true
        updateDrawableSize()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        if videoLayer.contentsGravity != .resizeAspect {
            videoLayer.contentsGravity = .resizeAspect
        }
        CATransaction.commit()
        updateDrawableSize()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateDrawableSize()
    }

    func updateDrawableSize() {
        let scale = traitCollection.displayScale
        let scaleValue = scale > 0 ? scale : 1
        if metalLayer.contentsScale != scaleValue {
            metalLayer.contentsScale = scaleValue
        }
        if let pinnedDrawableSize {
            if metalLayer.drawableSize != pinnedDrawableSize {
                metalLayer.drawableSize = pinnedDrawableSize
            }
            return
        }
        let targetSize = CGSize(
            width: max(1, bounds.width * scaleValue),
            height: max(1, bounds.height * scaleValue)
        )
        if metalLayer.drawableSize != targetSize {
            metalLayer.drawableSize = targetSize
        }
    }
}
