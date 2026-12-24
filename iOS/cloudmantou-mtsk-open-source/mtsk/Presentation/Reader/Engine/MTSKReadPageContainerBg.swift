//
//  MTSKReadPageContainerBg.swift
//  mtsk
//
//  Ported from 香色闺阁 (ReadPageContainerBg).
//  Simulation PageCurl back-side reflection view controller.
//

import UIKit

public final class MTSKReadPageContainerBg: UIViewController {
    public var chapterIndex: Int = 0
    public var pageIndex: Int = 0
    public let bgImageView = UIImageView()
    private let translucentOverlay = UIView()

    public override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
    }

    private func setupUI() {
        view.backgroundColor = .systemBackground
        bgImageView.contentMode = .scaleToFill
        bgImageView.isOpaque = true
        bgImageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bgImageView)

        // 纸张半透透光滤镜层，跟随当前阅读背景色呈现纸质书背光效果
        translucentOverlay.backgroundColor = view.backgroundColor?.withAlphaComponent(0.55)
            ?? UIColor.systemBackground.withAlphaComponent(0.55)
        translucentOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(translucentOverlay)

        NSLayoutConstraint.activate([
            bgImageView.topAnchor.constraint(equalTo: view.topAnchor),
            bgImageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bgImageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bgImageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            translucentOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            translucentOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            translucentOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            translucentOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    /// 同步背面底色与半透纸张滤镜颜色，避免非白色主题下翻页背面发白。
    public func applyBackTint(_ color: UIColor) {
        loadViewIfNeeded()
        view.backgroundColor = color
        translucentOverlay.backgroundColor = color.withAlphaComponent(0.55)
    }

    /// 核心算法：截取正向页面的位图并执行水平镜像反转，呈现纸质书背面翻卷效果
    public func mirrored(by view: UIView) {
        guard view.bounds.width > 1, view.bounds.height > 1 else { return }
        loadViewIfNeeded()

        let format = UIGraphicsImageRendererFormat.default()
        if let scale = view.window?.screen.scale, scale > 0 {
            format.scale = scale
        }
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds, format: format)
        let snapshot = renderer.image { ctx in
            view.layer.render(in: ctx.cgContext)
        }

        guard let cgImage = snapshot.cgImage else { return }

        // 使用 .upMirrored 达成水平镜像翻转
        let mirroredImage = UIImage(
            cgImage: cgImage,
            scale: snapshot.scale,
            orientation: .upMirrored
        )

        bgImageView.image = mirroredImage
    }
}
